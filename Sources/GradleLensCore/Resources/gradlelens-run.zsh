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
