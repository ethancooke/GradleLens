#!/bin/zsh -f
# User-invoked only. Leave the terminal streams and Gradle exit code intact.
emulate -L zsh
zmodload zsh/datetime || exit 2
(( $# )) || { print -u2 "Usage: gradlelens-run.zsh ./gradlew [Gradle arguments]"; exit 2; }
binary=$1
shift
helper="${0:A:h}/gradlelens.init.gradle.kts"
installed="${GRADLE_USER_HOME:-$HOME/.gradle}/init.d/gradlelens.init.gradle.kts"
init_args=(-I "$helper")
if [[ -f "$installed" ]]; then
    if ! /usr/bin/cmp -s "$installed" "$helper"; then
        print -u2 "A different GradleLens helper is installed at $installed. Review it in Settings before using the launcher."
        exit 2
    fi
    init_args=()
fi
inbox="$PWD/.gradle/gradlelens/runs"
session=$(/usr/bin/uuidgen) || exit 2
folder="$inbox/.session-$session"
(umask 077; mkdir -p "$inbox" && mkdir "$folder") || exit 2
# Only serialize allowlisted options. Gradle can restore an earlier StartParameter on cache hits.
rerun=false
flags=()
workers=null
expect_workers=false
for arg in "$@"; do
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
integer started=$(( EPOCHREALTIME * 1000 ))
GRADLELENS_SESSION=$session "$binary" "${init_args[@]}" "$@"
result=$?
integer ended=$(( EPOCHREALTIME * 1000 ))
if [[ -s "$folder/events.json" ]]; then
    (
        umask 077
        {
            printf '{"schemaVersion":3,"startMs":%d,"endMs":%d,"exitCode":%d,"rerun":%s,"flags":[%s],"workers":%s,"events":' "$started" "$ended" "$result" "$rerun" "${(j:,:)flags}" "$workers" &&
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
