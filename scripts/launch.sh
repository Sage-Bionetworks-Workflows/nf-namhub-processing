#!/usr/bin/env bash
# Launches this project's runs on Seqera in the complementaire-project workspace, and watches them.
#
#   scripts/launch.sh [--after RUN_ID] [--dry-run] RUN...
#
# RUN is a name from the table in run_config below: sra2fastq_<accession> (sra2fastq_gse195688),
# rnaseq, atacseq, scrnaseq, scrnaseq_arc, temposeq, cell_qc, report or scdownstream.
#
# For each RUN, in order:
#   1. With --after, wait for that Seqera run to succeed first; stop if it does not.
#   2. Check that every file on the workspace bucket that the RUN's samplesheet names exists.
#   3. Refuse to launch if a run of the same name is already submitted or running.
#   4. Upload samplesheets/<RUN>.csv to s3://<bucket>/samplesheets/namhub-processing/<RUN>/ through
#      Seqera Data Explorer, which writes with the workspace's AWS credentials.
#   5. Launch: params/<RUN>.yml plus input and outdir, the pinned revision, -profile sage,
#      conf/retries.config followed by the run's own Nextflow config, and the run's pre-run script
#      where it has one.
# Then it prints each launched run's status changes and failed tasks until every run has ended.
# Each run is recorded in the Synapse `runs` table when it launches, and its status and metrics when
# it ends (scripts/synapse_tables.py).
# --dry-run prints the launches instead of uploading and launching, after the checks.
#
# Needs tw, with TOWER_ACCESS_TOKEN, TOWER_API_ENDPOINT and TOWER_WORKSPACE_ID set, and uv with
# Synapse credentials for the tables. Runs from any directory; paths resolve against the repository
# root.

set -uo pipefail

REPO=$(cd "$(dirname "$0")/.." && pwd)
BUCKET=complementaire-project-tower-bucket
PRE_RUN=$REPO/conf/nxf_25.10.4.pre-run.sh
RETRIES=$REPO/conf/retries.config

# Pipeline, revision, outdir under outputs/, extra Nextflow config, and whether the run needs the
# Nextflow 25.10.4 pre-run script (the compute environment runs 25.10.2). The DAG-factory entries in
# orca-recipes/namhub_processing_configs.yaml carry the same pipelines and revisions.
run_config() {
    PIPELINE= REVISION= OUTDIR= CONFIG= NEEDS_PRE_RUN=no PARAMS=
    case $1 in
        sra2fastq_gse*)
            PIPELINE=https://github.com/Sage-Bionetworks-Workflows/nf-sra2fastq REVISION=v0.2.0
            OUTDIR=$1 NEEDS_PRE_RUN=yes ;;
        rnaseq)
            PIPELINE=https://github.com/nf-core/rnaseq REVISION=3.26.0 OUTDIR=rnaseq_GRCh38 ;;
        atacseq)
            PIPELINE=https://github.com/nf-core/atacseq REVISION=2.1.2 OUTDIR=atacseq_GRCh38
            CONFIG=$REPO/conf/macs2_nolambda.config ;;
        scrnaseq)
            PIPELINE=https://github.com/nf-core/scrnaseq REVISION=4.2.0 OUTDIR=scrnaseq_GRCh38 ;;
        scrnaseq_arc)
            PIPELINE=https://github.com/nf-core/scrnaseq REVISION=4.2.0 OUTDIR=multiome_GRCh38 ;;
        temposeq|cell_qc|report)
            PIPELINE=https://github.com/Sage-Bionetworks-Workflows/nf-namhub-processing REVISION=v0.1.0
            OUTDIR=$1 NEEDS_PRE_RUN=yes ;;
        scdownstream)
            PIPELINE=https://github.com/nf-core/scdownstream
            REVISION=9b46a2b66047781886d7b2f33dba63f586054872 OUTDIR=scdownstream ;;
        *) return 1 ;;
    esac
    [[ -f $REPO/params/$1.yml ]] && PARAMS=$REPO/params/$1.yml
    return 0
}

die() { echo "launch.sh: $*" >&2; exit 1; }

# Records in the Synapse tables; a failure here is reported and does not stop a launch.
synapse_tables() {
    local out
    out=$(uv run --quiet "$REPO/scripts/synapse_tables.py" "$@" 2>&1) \
        || echo "launch.sh: recording in Synapse failed: synapse_tables.py $1"
    grep -v -i 'warn' <<<"$out" || true
}

run_status() { tw runs view -i "$1" 2>/dev/null | awk -F'|' '/ Status /{gsub(/ /,"",$2); print $2}'; }
failed_tasks() { tw runs view -i "$1" tasks 2>/dev/null | grep -E 'FAILED|ABORTED' | sort; }
last_log() { tw runs view -i "$1" log 2>/dev/null | grep -v '^$' | tail -15; }

# Waits for one run to end; returns 0 only if it succeeded.
wait_for() {
    local id=$1 s prev=
    while true; do
        s=$(run_status "$id")
        [[ -n $s && $s != "$prev" ]] && echo "run $id: $s" && prev=$s
        case $s in
            SUCCEEDED) return 0 ;;
            FAILED|CANCELLED|UNKNOWN) echo "run $id last log lines:"; last_log "$id"; return 1 ;;
        esac
        sleep 60
    done
}

# Prints the names in one folder of the bucket, one per line, folders without their trailing slash.
bucket_ls() {
    tw data-links browse --name "$BUCKET" -c "$CRED" --path "$1" 2>/dev/null \
        | awk -F'|' 'NF >= 3 && ($1 ~ /FILE|FOLDER/) {gsub(/^ +| +$/, "", $2); sub(/\/$/, "", $2); print $2}'
}

# Every s3://<bucket>/ path the samplesheet names must exist. Prints the missing ones.
missing_inputs() {
    local path dir name
    grep -o "s3://$BUCKET/[^,\"]*" "$1" | sort -u | while read -r path; do
        path=${path#s3://$BUCKET/}
        dir=$(dirname "$path") name=$(basename "$path")
        bucket_ls "$dir" | grep -qxF "$name" || echo "s3://$BUCKET/$path"
    done
}

AFTER= DRY_RUN=no RUNS=()
while (( $# )); do
    case $1 in
        --after) AFTER=${2:-}; [[ -n $AFTER ]] || die "--after needs a run ID"; shift 2 ;;
        --dry-run) DRY_RUN=yes; shift ;;
        -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
        -*) die "unknown option $1" ;;
        *) RUNS+=("$1"); shift ;;
    esac
done
(( ${#RUNS[@]} )) || die "name at least one run; see --help"

command -v tw >/dev/null || die "tw is not installed"
[[ -n ${TOWER_ACCESS_TOKEN:-} && -n ${TOWER_WORKSPACE_ID:-} ]] \
    || die "TOWER_ACCESS_TOKEN and TOWER_WORKSPACE_ID must be set"
for run in "${RUNS[@]}"; do
    run_config "$run" || die "unknown run $run"
    [[ -f $REPO/samplesheets/$run.csv ]] || die "no samplesheet samplesheets/$run.csv"
done

# The workspace's AWS credentials, which Data Explorer uses to read and write the bucket.
CRED=$(tw credentials list 2>/dev/null | awk -F'|' '$2 ~ /aws/ && $3 ~ /complementaire-project/ {gsub(/ /,"",$1); print $1; exit}')
[[ -n $CRED ]] || die "no AWS credentials named complementaire-project in the workspace"

if [[ -n $AFTER ]]; then
    wait_for "$AFTER" || die "run $AFTER did not succeed; nothing launched"
fi

# Checks for every run before launching any of them.
ACTIVE=$(tw runs list 2>/dev/null | awk -F'|' '$2 ~ /SUBMITTED|RUNNING/ {gsub(/^ +| +$/, "", $4); print $4}')
for run in "${RUNS[@]}"; do
    missing=$(missing_inputs "$REPO/samplesheets/$run.csv")
    [[ -z $missing ]] || die "$run: its samplesheet names files that are not on the bucket:
$missing"
    grep -qxF "$run" <<<"$ACTIVE" && die "$run: a run of that name is already submitted or running"
done

IDS=()
for run in "${RUNS[@]}"; do
    run_config "$run"
    params=$(mktemp)
    { [[ -n $PARAMS ]] && cat "$PARAMS"
      echo "input: s3://$BUCKET/samplesheets/namhub-processing/$run/$run.csv"
      echo "outdir: s3://$BUCKET/outputs/$OUTDIR/"
    } > "$params"
    config=$(mktemp)
    { cat "$RETRIES"; [[ -n $CONFIG ]] && { echo; cat "$CONFIG"; }; } > "$config"
    args=(launch "$PIPELINE" --revision "$REVISION" --profile sage --name "$run" --params-file "$params"
          --config "$config")
    [[ $NEEDS_PRE_RUN == yes ]] && args+=(--pre-run "$PRE_RUN")

    if [[ $DRY_RUN == yes ]]; then
        echo "== $run (dry run)"
        echo "upload samplesheets/$run.csv to s3://$BUCKET/samplesheets/namhub-processing/$run/"
        echo "tw ${args[*]}"
        grep -v -e '^ *#' -e '^ *$' "$params" | sed 's/^/    /'
        echo "Nextflow config: conf/retries.config${CONFIG:+, then ${CONFIG#$REPO/}}"
        rm -f "$params" "$config"
        continue
    fi

    tw data-links upload --name "$BUCKET" -c "$CRED" -o "samplesheets/namhub-processing/$run" \
        --silent "$REPO/samplesheets/$run.csv" >/dev/null 2>&1 \
        || die "$run: uploading the samplesheet failed"
    id=$(tw "${args[@]}" 2>&1 | grep -o 'Workflow [A-Za-z0-9]* submitted' | awk '{print $2}')
    rm -f "$params" "$config"
    [[ -n $id ]] || die "$run: launch failed"
    echo "launched $run: $id  https://tower.sagebionetworks.org/orgs/Sage-Bionetworks/workspaces/complementaire-project/watch/$id"
    synapse_tables launched --run-id "$id" --name "$run" --pipeline "$PIPELINE" --revision "$REVISION" \
        --outdir "s3://$BUCKET/outputs/$OUTDIR/" --samplesheet "$REPO/samplesheets/$run.csv"
    IDS+=("$id")
done
[[ $DRY_RUN == yes ]] && exit 0

# Watch every launched run until each has ended.
pids=()
for id in "${IDS[@]}"; do
    ( prevfail=
      wait_for "$id" &
      w=$!
      while kill -0 "$w" 2>/dev/null; do
          f=$(failed_tasks "$id")
          [[ -n $f && $f != "$prevfail" ]] && printf 'run %s failed tasks:\n%s\n' "$id" "$f" && prevfail=$f
          sleep 60
      done
      wait "$w"; rc=$?
      synapse_tables ended --run-id "$id"
      exit $rc ) &
    pids+=($!)
done
status=0
for p in "${pids[@]}"; do wait "$p" || status=1; done
echo "all runs ended"
exit $status
