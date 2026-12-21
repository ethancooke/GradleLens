package com.gradlelens.collector;

import java.io.BufferedReader;
import java.io.File;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.TreeSet;
import java.util.UUID;
import java.util.concurrent.ConcurrentLinkedQueue;
import java.util.function.Consumer;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import org.gradle.api.GradleScriptException;
import org.gradle.api.flow.BuildWorkResult;
import org.gradle.api.provider.ListProperty;
import org.gradle.api.provider.Property;
import org.gradle.api.services.BuildService;
import org.gradle.api.services.BuildServiceParameters;
import org.gradle.tooling.events.FinishEvent;
import org.gradle.tooling.events.OperationCompletionListener;
import org.gradle.tooling.events.task.TaskExecutionResult;
import org.gradle.tooling.events.task.TaskFailureResult;
import org.gradle.tooling.events.task.TaskFinishEvent;
import org.gradle.tooling.events.task.TaskOperationResult;
import org.gradle.tooling.events.task.TaskSkippedResult;
import org.gradle.tooling.events.task.TaskSuccessResult;

public abstract class GradleLensCollector implements BuildService<GradleLensCollector.Params>,
        OperationCompletionListener, AutoCloseable, Consumer<BuildWorkResult> {

    public interface Params extends BuildServiceParameters {
        Property<String> getHome();
        Property<String> getRoot();
        Property<String> getDirectory();
        ListProperty<String> getRequests();
        ListProperty<String> getExclusions();
        Property<String> getVersion();
        ListProperty<String> getFlags();
        Property<Boolean> getBuildCacheEnabled();
        Property<Boolean> getConfigurationCacheActive();
    }

    private static final Pattern CHANGED_INPUT = Pattern.compile(
            "^(?:Value of input property|Input property|Input file property) '([A-Za-z_][A-Za-z0-9_.-]{0,79})' (?:has changed|file |has been added|has been removed)",
            Pattern.CASE_INSENSITIVE
    );
    private static final Pattern SENSITIVE = Pattern.compile(
            "password|passwd|credential|token|secret|signing|private|key|authorization|auth|cookie|bearer",
            Pattern.CASE_INSENSITIVE
    );
    private static final Pattern PROPERTY_READ = Pattern.compile(
            "\\b(gradleProperty|hasProperty|findProperty|property)\\s*\\(\\s*[\"']([A-Za-z_][A-Za-z0-9_.-]{0,79})[\"']\\s*\\)"
    );
    private static final Pattern ORDERING = Pattern.compile(
            "\\b(mustRunAfter|shouldRunAfter|dependsOn|finalizedBy)\\s*\\(\\s*[\"'](:?[A-Za-z0-9_:-]{1,120})[\"']\\s*\\)"
    );
    private static final Pattern SEGMENT = Pattern.compile("[A-Za-z0-9_-]{1,80}");
    private static final Pattern SESSION_ID = Pattern.compile("[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}");
    private static final Pattern COMMIT_HEX = Pattern.compile("[a-f0-9]{40,64}");
    private static final Pattern PROP_KEY = Pattern.compile("[A-Za-z_][A-Za-z0-9_.-]{0,79}");
    private static final String PROJECTS_HEADER = "# GradleLens included projects v1";
    private static final String COLLECTOR_VERSION = "0.3.0";

    // Configuration cache replays parameters. Identity and timestamps must be runtime observations.
    private final String id = UUID.randomUUID().toString();
    private final ConcurrentLinkedQueue<Map<String, Object>> rows = new ConcurrentLinkedQueue<>();
    private volatile String outcome = "unknown";
    private volatile String failure = null;
    private volatile boolean scriptFailed = false;
    private volatile boolean incomplete = false;

    @Override
    public void accept(BuildWorkResult result) {
        Throwable problem = result.getFailure().orElse(null);
        outcome = problem == null ? "succeeded" : "failed";
        Throwable current = problem;
        Throwable last = null;
        boolean sawScript = false;
        for (int depth = 0; depth < 10 && current != null; depth++) {
            last = current;
            if (current instanceof GradleScriptException) {
                sawScript = true;
            }
            current = current.getCause();
        }
        scriptFailed = sawScript;
        failure = last == null ? null : last.getClass().getSimpleName();
    }

    // Free-form messages can contain absolute paths, file contents or credentials.
    private static String reason(String text) {
        String lower = text.toLowerCase(Locale.ROOT);
        if (lower.contains("no history")) return "No previous execution history";
        if (lower.contains("rerun")) return "Forced re-execution";
        if (lower.contains("previously") && lower.contains("failed")) return "Previous execution failed";
        if (lower.contains("output") && lower.contains("removed")) return "Output removed";
        if (lower.contains("input")) return "Input changed";
        if (lower.contains("no outputs") || lower.contains("not declared any outputs")) return "No declared outputs";
        if (lower.contains("implementation")) return "Implementation changed";
        return "Other execution reason";
    }

    private static String ineligibleCacheReason(List<String> rawReasons) {
        for (String text : rawReasons) {
            if (text == null) {
                continue;
            }
            String lower = text.toLowerCase(Locale.ROOT);
            if (lower.contains("not declared any outputs") || lower.contains("no outputs")) {
                return "No declared outputs";
            }
            if (lower.contains("overlapping") || lower.contains("exclusive access")) {
                return "Overlapping outputs";
            }
            if (lower.contains("caching has not been enabled")) {
                return "Caching not enabled for task";
            }
            if (lower.contains("caching has been disabled")
                    || lower.contains("caching disabled")
                    || lower.contains("do not cache")
                    || lower.contains("donotcacheif")) {
                return "Caching disabled for task";
            }
            if (lower.contains("not cacheable")) {
                return "Task not cacheable";
            }
            if (lower.contains("unknown implementation")) {
                return "Unknown task implementation";
            }
        }
        return null;
    }

    private List<Map<String, Object>> scripts(File root) throws Exception {
        Path base = root.toPath().toRealPath();
        Set<String> directories = new LinkedHashSet<>();
        directories.add("");
        for (Map<String, Object> task : rows) {
            String taskPath = String.valueOf(task.get("path"));
            if (taskPath.startsWith(":")) {
                taskPath = taskPath.substring(1);
            }
            String[] parts = taskPath.split(":");
            if (parts.length >= 2 && parts.length <= 9) {
                boolean valid = true;
                StringBuilder dir = new StringBuilder();
                for (int i = 0; i < parts.length - 1; i++) {
                    if (!SEGMENT.matcher(parts[i]).matches()) {
                        valid = false;
                        break;
                    }
                    dir.append(parts[i]).append('/');
                }
                if (valid) {
                    directories.add(dir.toString());
                }
            }
            if (directories.size() == 32) {
                break;
            }
        }
        List<String> names = new ArrayList<>();
        names.add("settings.gradle");
        names.add("settings.gradle.kts");
        for (String dir : directories) {
            names.add(dir + "build.gradle");
            names.add(dir + "build.gradle.kts");
        }
        int remaining = 1024 * 1024;
        MessageDigest digest = MessageDigest.getInstance("SHA-256");
        Base64.Encoder encoder = Base64.getEncoder();
        List<Map<String, Object>> found = new ArrayList<>();
        for (String name : names) {
            try {
                Path path = base.resolve(name);
                if (!Files.isRegularFile(path, LinkOption.NOFOLLOW_LINKS) || !path.toRealPath().equals(path)) {
                    continue;
                }
                int limit = Math.min(remaining, 262144);
                if (Files.size(path) > limit) {
                    continue;
                }
                byte[] bytes;
                try (InputStream in = Files.newInputStream(path, LinkOption.NOFOLLOW_LINKS)) {
                    bytes = in.readNBytes(limit + 1);
                }
                if (bytes.length > limit) {
                    continue;
                }
                remaining -= bytes.length;
                List<Map<String, Object>> markers = new ArrayList<>();
                String content = new String(bytes, StandardCharsets.UTF_8);
                String[] lines = content.split("\\R", -1);
                for (int i = 0; i < lines.length && markers.size() < 128; i++) {
                    String line = lines[i];
                    if (line.length() > 4096 || line.stripLeading().startsWith("//")) {
                        continue;
                    }
                    int commentIndex = line.indexOf("//");
                    String code = commentIndex >= 0 ? line.substring(0, commentIndex) : line;
                    collectMarkers(PROPERTY_READ, code, i + 1, markers);
                    collectMarkers(ORDERING, code, i + 1, markers);
                }
                Map<String, Object> entry = new LinkedHashMap<>();
                entry.put("file", name);
                entry.put("sha256", encoder.encodeToString(digest.digest(bytes)));
                entry.put("markers", markers);
                found.add(entry);
            } catch (Exception ignored) {
                // Skip unreadable or non-regular script candidates.
            }
        }
        return found;
    }

    private static void collectMarkers(Pattern pattern, String code, int lineNumber, List<Map<String, Object>> markers) {
        Matcher matcher = pattern.matcher(code);
        while (matcher.find() && markers.size() < 128) {
            String value = matcher.group(2);
            if (!SENSITIVE.matcher(value).find()) {
                Map<String, Object> marker = new LinkedHashMap<>();
                marker.put("kind", matcher.group(1));
                marker.put("name", value);
                marker.put("line", lineNumber);
                markers.add(marker);
            }
        }
    }

    @Override
    public void onFinish(FinishEvent event) {
        if (!(event instanceof TaskFinishEvent taskEvent)) {
            return;
        }
        try {
            TaskOperationResult r = taskEvent.getResult();
            String status;
            if (r instanceof TaskFailureResult) {
                status = "failed";
            } else if (r instanceof TaskSkippedResult skipped) {
                String msg = skipped.getSkipMessage();
                status = (msg != null && msg.toLowerCase(Locale.ROOT).contains("no-source")) ? "noSource" : "skipped";
            } else if (r instanceof TaskSuccessResult success) {
                if (success.isFromCache()) {
                    status = "fromCache";
                } else if (success.isUpToDate()) {
                    status = "upToDate";
                } else {
                    status = "executed";
                }
            } else {
                status = "unknown";
            }
            Boolean incremental = null;
            List<String> rawReasons = List.of();
            if (r instanceof TaskExecutionResult execution) {
                incremental = execution.isIncremental();
                List<String> er = execution.getExecutionReasons();
                if (er != null) {
                    rawReasons = er;
                }
            }
            Set<String> mappedReasons = new LinkedHashSet<>();
            Set<String> changedInputs = new LinkedHashSet<>();
            for (String text : rawReasons) {
                mappedReasons.add(reason(text));
                if (changedInputs.size() < 16) {
                    Matcher m = CHANGED_INPUT.matcher(text);
                    if (m.find()) {
                        String name = m.group(1);
                        if (!SENSITIVE.matcher(name).find()) {
                            changedInputs.add(name);
                        }
                    }
                }
            }
            String cacheEligibility;
            String cacheEligibilityReason;
            String ineligibleReason = ineligibleCacheReason(rawReasons);
            if ("fromCache".equals(status)) {
                cacheEligibility = "cacheable";
                cacheEligibilityReason = "Restored from build cache";
            } else if (ineligibleReason != null) {
                cacheEligibility = "ineligible";
                cacheEligibilityReason = ineligibleReason;
            } else {
                Params p = getParameters();
                boolean ccActive = Boolean.TRUE.equals(p.getConfigurationCacheActive().getOrElse(false));
                Boolean buildCacheEnabled = p.getBuildCacheEnabled().getOrNull();
                // On configuration-cache reuse, StartParameter.isBuildCacheEnabled() can replay the storing build's value.
                if (!ccActive && Boolean.FALSE.equals(buildCacheEnabled)) {
                    cacheEligibility = "disabled";
                    cacheEligibilityReason = "Build cache disabled for this build";
                } else {
                    cacheEligibility = "unknown";
                    cacheEligibilityReason = ccActive
                            ? "Unconfirmed with configuration cache"
                            : "Cache eligibility not exposed by task event";
                }
            }
            Map<String, Object> row = new LinkedHashMap<>();
            row.put("path", taskEvent.getDescriptor().getTaskPath());
            row.put("result", status);
            row.put("startMs", r.getStartTime());
            row.put("endMs", r.getEndTime());
            row.put("incremental", incremental);
            row.put("reasons", new ArrayList<>(mappedReasons));
            row.put("changedInputs", new ArrayList<>(changedInputs));
            row.put("cacheEligibility", cacheEligibility);
            row.put("cacheEligibilityReason", cacheEligibilityReason);
            rows.add(row);
        } catch (Exception ignored) {
            incomplete = true;
        }
    }

    private static boolean hasAutomaticInitScript(File home) {
        return new File(home, "init.d/gradlelens.init.gradle.kts").exists()
                || new File(home, "init.d/gradlelens.init.gradle").exists();
    }

    private static String relativeDirectory(File directory, File root) {
        try {
            Path rootPath = root.toPath().toAbsolutePath().normalize();
            Path dirPath = directory.toPath().toAbsolutePath().normalize();
            if (!dirPath.startsWith(rootPath)) {
                return "";
            }
            return rootPath.relativize(dirPath).toString();
        } catch (Exception ignored) {
            return "";
        }
    }

    @Override
    public void close() {
        try {
            Params p = getParameters();
            File root = new File(p.getRoot().get());
            File inbox = new File(root, ".gradle/gradlelens/runs");
            String envClient = System.getenv("GRADLELENS_SESSION");
            String client = (envClient != null && SESSION_ID.matcher(envClient).matches()) ? envClient.toLowerCase(Locale.ROOT) : null;
            File session = null;
            if (client != null) {
                Path candidate = new File(inbox, ".session-" + client).toPath();
                if (Files.isDirectory(candidate, LinkOption.NOFOLLOW_LINKS)) {
                    session = candidate.toFile();
                }
            }
            if (envClient != null && !envClient.isEmpty() && session == null) {
                return;
            }
            // Read at execution time so changing a checkbox also affects cached configurations.
            File home = new File(p.getHome().get());
            if (session == null && hasAutomaticInitScript(home)) {
                File scope = new File(home, "gradlelens/projects-v1.txt");
                if (!scope.isFile()) {
                    return;
                }
                String canonical = root.getCanonicalPath();
                boolean included = false;
                try (BufferedReader reader = Files.newBufferedReader(scope.toPath(), StandardCharsets.UTF_8)) {
                    String header = reader.readLine();
                    if (PROJECTS_HEADER.equals(header)) {
                        String line;
                        while ((line = reader.readLine()) != null) {
                            if (canonical.equals(line)) {
                                included = true;
                                break;
                            }
                        }
                    }
                }
                if (!included) {
                    return;
                }
            }
            File destination = session != null ? session : inbox;
            String head = readSmallTrimmed(new File(root, ".git/HEAD"), 512);
            String ref = (head != null && head.startsWith("ref: refs/heads/")) ? head.substring("ref: ".length()) : null;
            String commit = null;
            if (ref != null && !ref.contains("..")) {
                String resolved = readSmallTrimmed(new File(root, ".git/" + ref), 128);
                if (resolved != null && COMMIT_HEX.matcher(resolved).matches()) {
                    commit = resolved;
                }
            } else if (head != null && COMMIT_HEX.matcher(head).matches()) {
                commit = head;
            }
            List<String> names = null;
            if (session != null) {
                File trace = new File(session, "explain");
                if (trace.isFile() && trace.length() <= 16384) {
                    try {
                        List<String> lines = Files.readAllLines(trace.toPath(), StandardCharsets.UTF_8);
                        TreeSet<String> filtered = new TreeSet<>();
                        for (String key : lines) {
                            if (PROP_KEY.matcher(key).matches() && !SENSITIVE.matcher(key).find()) {
                                filtered.add(key);
                            }
                        }
                        if (filtered.size() <= 128) {
                            names = new ArrayList<>(filtered);
                        }
                    } catch (Exception ignored) {
                        names = null;
                    }
                }
            }
            List<Map<String, Object>> tracedScripts = null;
            if (names != null) {
                try {
                    tracedScripts = scripts(root);
                } catch (Exception ignored) {
                    tracedScripts = null;
                }
            }
            Map<String, Object> payload = new LinkedHashMap<>();
            payload.put("projectProperties", names);
            payload.put("scripts", tracedScripts);
            payload.put("schemaVersion", 2);
            payload.put("collectorVersion", COLLECTOR_VERSION);
            payload.put("id", id);
            payload.put("observedMs", System.currentTimeMillis());
            payload.put("outcome", outcome);
            payload.put("failure", failure);
            payload.put("partial", incomplete);
            payload.put("scriptFailed", scriptFailed);
            payload.put("requests", p.getRequests().get());
            payload.put("exclusions", p.getExclusions().get());
            payload.put("directory", relativeDirectory(new File(p.getDirectory().get()), root));
            payload.put("gradle", p.getVersion().get());
            payload.put("jdk", System.getProperty("java.version"));
            payload.put("flags", p.getFlags().get());
            payload.put("branch", ref != null ? ref.substring("refs/heads/".length()) : null);
            payload.put("commit", commit);
            payload.put("tasks", new ArrayList<>(rows));
            if (session != null && client != null) {
                payload.put("session", client);
            }

            Path folder = Files.createDirectories(destination.toPath());
            Path tmp = Files.createTempFile(folder, ".capture-", ".tmp");
            try {
                Files.writeString(tmp, JsonWriter.toJson(payload), StandardCharsets.UTF_8);
                String name = session == null ? "scan-" + id + ".json" : "events.json";
                Files.move(tmp, folder.resolve(name), StandardCopyOption.ATOMIC_MOVE);
            } finally {
                Files.deleteIfExists(tmp);
            }
        } catch (Exception ignored) {
            System.err.println("GradleLens could not save this run. Check project directory permissions.");
        }
    }

    private static String readSmallTrimmed(File file, long maxBytes) {
        try {
            if (!file.isFile() || file.length() >= maxBytes) {
                return null;
            }
            return Files.readString(file.toPath(), StandardCharsets.UTF_8).trim();
        } catch (Exception ignored) {
            return null;
        }
    }
}
