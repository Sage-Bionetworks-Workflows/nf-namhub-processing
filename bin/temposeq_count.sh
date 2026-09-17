#!/usr/bin/env bash
# Count TempO-Seq reads per probe, for one sample.
#
# Follows EPA's CompTox-httrpl `alignAndCount`, the maintained reference implementation of this
# assay and the descendant of the pipeline both TAMU papers cite through House et al. 2017:
#
#   hisat2 -q --dta --no-spliced-alignment --trim3 N -x IDX -U FQ
#     | samtools view -b -q Q | samtools sort | samtools idxstats
#
# Over a probe reference, idxstats IS the per-probe count table: one row per probe, with the number
# of alignments to it. There is no GTF, no featureCounts and no HTSeq in this assay.
#
# One departure: there is no --trim3. The FASTP process has already cut
# reads to the probe length, as TAMU's GEO records describe, which is the same cut one step earlier.
#
# Outputs, under --outdir:
#   <sample>.probe_counts.tsv      probe_id, count: what temposeq_qc.R reads
#   <sample>.hisat2.summary.txt    hisat2 --new-summary: n_reads for temposeq_qc.R, and MultiQC's
#                                  hisat2 module reads it
#
# Usage:
#   temposeq_count.sh --sample ID --fastq TRIMMED.fastq.gz --index DIR/probes --outdir DIR
#                     [--mapq 60] [--threads 1]
#
#   --mapq   samtools MAPQ floor, default 60 as in httrpl. hisat2 scores a read with one
#            alignment 60 and a read with several equal alignments 1, so 60 counts uniquely placed
#            reads only.

set -euo pipefail

SAMPLE=""; FASTQ=""; INDEX=""; OUTDIR=""
MAPQ=60; THREADS=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sample)   SAMPLE="$2"; shift 2 ;;
    --fastq)    FASTQ="$2"; shift 2 ;;
    --index)    INDEX="$2"; shift 2 ;;
    --outdir)   OUTDIR="$2"; shift 2 ;;
    --mapq)     MAPQ="$2"; shift 2 ;;
    --threads)  THREADS="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

for req in SAMPLE FASTQ INDEX OUTDIR; do
  if [[ -z "${!req}" ]]; then
    echo "--$(echo "$req" | tr 'A-Z' 'a-z') is required" >&2
    exit 2
  fi
done
[[ -s "$FASTQ" ]] || { echo "missing fastq: $FASTQ" >&2; exit 1; }
[[ -s "${INDEX}.1.ht2" ]] || { echo "no hisat2 index at ${INDEX}" >&2; exit 1; }

mkdir -p "$OUTDIR"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# --- align and count --------------------------------------------------------------------
# samtools idxstats needs a sorted, indexed BAM, so this writes one rather than streaming straight
# through as httrpl does. The BAM is temporary; the counts are the output.
echo "==> $SAMPLE: hisat2 -> samtools idxstats (MAPQ >= ${MAPQ})"
hisat2 \
  -q --dta --no-spliced-alignment \
  -p "$THREADS" \
  -x "$INDEX" \
  -U "$FASTQ" \
  --new-summary --summary-file "$OUTDIR/${SAMPLE}.hisat2.summary.txt" \
  | samtools view -b -q "$MAPQ" - \
  | samtools sort -@ "$THREADS" -T "$TMP/sort" -o "$TMP/aligned.bam" -
samtools index "$TMP/aligned.bam"

# idxstats columns: reference, length, mapped, unmapped. The trailing "*" row counts reads that
# aligned nowhere; it is dropped because the table is per probe, and the read total is in the
# hisat2 summary that temposeq_qc.R reads.
{
  printf 'probe_id\tcount\n'
  samtools idxstats "$TMP/aligned.bam" | awk -F'\t' '$1 != "*" { print $1 "\t" $3 }'
} > "$OUTDIR/${SAMPLE}.probe_counts.tsv"

TOTAL=$(awk -F'\t' 'NR > 1 { s += $2 } END { print s + 0 }' "$OUTDIR/${SAMPLE}.probe_counts.tsv")
PROBES=$(awk -F'\t' 'NR > 1 && $2 > 0' "$OUTDIR/${SAMPLE}.probe_counts.tsv" | wc -l | tr -d ' ')
echo "    $TOTAL alignments counted across $PROBES probes with at least one"
