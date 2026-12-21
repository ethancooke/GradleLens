#!/bin/zsh -f
# User-invoked only. Leave the terminal streams and Gradle exit code intact.
emulate -L zsh
zmodload zsh/datetime || exit 2
explain=false
if [[ "$1" == --explain ]]; then
    explain=true
    shift
fi
(( $# )) || { print -u2 "Usage: gradlelens-run.zsh ./gradlew [Gradle arguments]"; exit 2; }
binary=$1
shift
helper="${0:A:h}/gradlelens.init.gradle"
bundled_jar="${0:A:h}/gradlelens-collector.jar"
gradle_home="${GRADLE_USER_HOME:-$HOME/.gradle}"
installed="$gradle_home/init.d/gradlelens.init.gradle"
installed_jar="$gradle_home/gradlelens/gradlelens-collector.jar"
legacy_installed="$gradle_home/init.d/gradlelens.init.gradle.kts"
init_args=(-I "$helper")
if [[ -e "$legacy_installed" || -L "$legacy_installed" ]]; then
    print -u2 "An earlier GradleLens helper is installed at $legacy_installed. Update it in Settings before using the launcher."
    exit 2
fi
if [[ -e "$installed" || -L "$installed" || -e "$installed_jar" || -L "$installed_jar" ]]; then
    if [[ ! -f "$installed" || -L "$installed" || ! -f "$installed_jar" || -L "$installed_jar" ]] \
        || ! /usr/bin/cmp -s "$installed" "$helper" \
        || ! /usr/bin/cmp -s "$installed_jar" "$bundled_jar"; then
        print -u2 "A different or incomplete GradleLens helper is installed in $gradle_home. Review it in Settings before using the launcher."
        exit 2
    fi
    init_args=()
fi
inbox="$PWD/.gradle/gradlelens/runs"
session=$(/usr/bin/uuidgen) || exit 2
session="${session:l}"
[[ "$session" =~ '^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$' ]] || exit 2
folder="$inbox/.session-$session"
staging_ready=false
cleanup() {
    if [[ "$staging_ready" == true && -d "$folder" ]]; then
        /bin/rm -rf "$folder" 2>/dev/null || true
    fi
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM
if (umask 077; mkdir -p "$inbox" && mkdir "$folder") 2>/dev/null; then
    staging_ready=true
else
    print -u2 "GradleLens could not save this run. Check project directory permissions."
    "$binary" "$@"
    exit $?
fi
# Only serialize allowlisted options. Gradle can restore an earlier StartParameter on cache hits.
rerun=false
flags=()
workers=null
expect_workers=false
expect_project=false
typeset -a property_names
for arg in "$@"; do
    if [[ "$explain" == true ]]; then
        prop=""
        if [[ "$expect_project" == true ]]; then
            prop="$arg"
            expect_project=false
        else
            case "$arg" in
                -P|--project-prop) expect_project=true ;;
                -P?*) prop="${arg#-P}" ;;
                --project-prop=*) prop="${arg#--project-prop=}" ;;
            esac
        fi
        name="${prop%%=*}"
        if [[ "$name" =~ '^[a-zA-Z_][a-zA-Z0-9_.-]{0,79}$' && ! "${name:l}" =~ 'password|passwd|credential|token|secret|signing|private|key|authorization|auth|cookie|bearer' ]]; then
            property_names+=("$name")
        fi
    fi
    if [[ "$expect_workers" == true ]]; then
        [[ "$arg" == <1-999999> ]] && workers=$(( 10#$arg ))
        expect_workers=false
        continue
    fi
    case "$arg" in
        --rerun-tasks) rerun=true ;;
        --max-workers) expect_workers=true ;;
        --max-workers=<1-999999>) workers=$(( 10#${arg#*=} )) ;;
        -m|--dry-run) flags+=('"dry run"') ;;
        --build-cache) flags+=('"build cache"') ;;
        --no-build-cache) flags+=('"no build cache"') ;;
        --parallel) flags+=('"parallel"') ;;
        --no-parallel) flags+=('"no parallel"') ;;
        --offline|--continue|--no-daemon|--refresh-dependencies|--profile|--configure-on-demand)
            flags+=("\"${arg#--}\"") ;;
    esac
done
if [[ "$explain" == true ]]; then
    (umask 077; printf '%s\n' "${property_names[@]}" > "$folder/explain") || print -u2 "GradleLens trace unavailable."
fi
integer started=$(( EPOCHREALTIME * 1000 ))
GRADLELENS_SESSION=$session "$binary" "${init_args[@]}" "$@"
result=$?
integer ended=$(( EPOCHREALTIME * 1000 ))
if [[ "$explain" == true && -f "$folder/explain" ]]; then /bin/rm "$folder/explain"; fi
if [[ -f "$folder/events.json" && ! -L "$folder/events.json" && -s "$folder/events.json" ]]; then
    (
        umask 077
        {
            printf '{"schemaVersion":3,"session":"%s","startMs":%d,"endMs":%d,"exitCode":%d,"rerun":%s,"flags":[%s],"workers":%s,"events":' "$session" "$started" "$ended" "$result" "$rerun" "${(j:,:)flags}" "$workers" &&
            cat "$folder/events.json" && printf '}\n'
        } > "$folder/run.tmp" &&
        mv "$folder/run.tmp" "$inbox/scan-$session.json" &&
        rm "$folder/events.json" && rmdir "$folder"
    ) || print -u2 "GradleLens could not save the client result."
else
    rmdir "$folder" 2>/dev/null
    print -u2 "GradleLens received no events here. Run from the Gradle root and check compatibility."
fi
exit $result
