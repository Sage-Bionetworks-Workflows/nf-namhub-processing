#!/usr/bin/env bash
# Build the TempO-Seq probe reference: a probe fasta, a probe-to-gene map and a hisat2 index.
#
# TempO-Seq reads map to a fixed panel of probes, not to a genome, so the whole reference is a few
# thousand 50 bp sequences. The default manifest (params.probe_manifest) is GSE105050's, the panel
# from House et al. 2017: 2,982 genes that include the S1500+ set TAMU ran, so a superset of TAMU's
# undeposited manifest rather than the same file. A center's own manifest works too; columns are
# found by name.
#
# Outputs, under --outdir:
#   probes.fa             one record per probe, Probe_ID as the name
#   probe2gene.tsv        probe_id, gene_symbol: what temposeq_qc.R sums genes over
#   hisat2/probes.*.ht2   the index temposeq_count.sh aligns to
#
# Usage:
#   build_probe_ref.sh --manifest FILE[.gz] --outdir DIR [--threads N]

set -euo pipefail

MANIFEST=""; OUTDIR=""; THREADS=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --manifest) MANIFEST="$2"; shift 2 ;;
    --outdir)   OUTDIR="$2"; shift 2 ;;
    --threads)  THREADS="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
[[ -n "$MANIFEST" && -n "$OUTDIR" ]] || { echo "--manifest and --outdir are required" >&2; exit 2; }
[[ -s "$MANIFEST" ]] || { echo "empty or missing manifest: $MANIFEST" >&2; exit 1; }

PROBES_FA="$OUTDIR/probes.fa"
PROBE2GENE="$OUTDIR/probe2gene.tsv"
mkdir -p "$OUTDIR/hisat2"

# --- fasta and probe-to-gene map --------------------------------------------------------
# The manifest is comma-separated with a header, no quoted fields, and CRLF line endings, so every
# field is stripped of \r. Columns are looked up by name: reading the wrong column as the sequence
# would build a reference that indexes cleanly and matches nothing.
echo "==> fasta and probe-to-gene map"
if [[ "$MANIFEST" == *.gz ]]; then gunzip -c "$MANIFEST"; else cat "$MANIFEST"; fi |
awk -F, -v fa="$PROBES_FA" -v map="$PROBE2GENE" '
  function clean(s) { gsub(/\r/, "", s); return s }
  NR == 1 {
    for (i = 1; i <= NF; i++) col[clean($i)] = i
    for (want = 1; want <= 3; want++) {
      name = (want == 1 ? "Probe_ID" : (want == 2 ? "Probe_Sequence" : "Gene_Symbol"))
      if (!(name in col)) { print "manifest has no " name " column" > "/dev/stderr"; exit 1 }
    }
    print "probe_id\tgene_symbol" > map
    next
  }
  {
    id = clean($col["Probe_ID"]); seq = clean($col["Probe_Sequence"]); gene = clean($col["Gene_Symbol"])
    if (id == "" || seq == "") { print "row " NR ": empty Probe_ID or Probe_Sequence" > "/dev/stderr"; exit 1 }
    # The GSE105050 manifest has been through a spreadsheet: SEPT1, SEPT5 and SEPT10 arrive as
    # 1-Sep, 5-Sep and 10-Sep. Probe_ID is <symbol>_<number> and was not converted, so the symbol
    # is recovered from it. MARCH1 and MARC1 would both become 1-Mar; this panel has no such pair,
    # but a center manifest might.
    if (gene ~ /^[0-9]+-(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)$/ && id ~ /_[0-9]+$/) {
      fixed = id; sub(/_[0-9]+$/, "", fixed)
      printf "    gene symbol %s restored to %s from %s\n", gene, fixed, id > "/dev/stderr"
      gene = fixed
    }
    print ">" id "\n" seq > fa
    print id "\t" gene > map
  }
'

# --- validate ---------------------------------------------------------------------------
# A malformed manifest indexes without complaint and then matches nothing, which would read as a
# mapping rate near zero and look like bad sequencing. Fail here instead.
echo "==> validating"
awk '
  /^>/ { name = substr($0, 2)
         if (name ~ /[[:space:]]/) { print "probe name has whitespace: " name > "/dev/stderr"; bad = 1 }
         if (name in seen) { print "duplicate Probe_ID: " name > "/dev/stderr"; bad = 1 }
         seen[name] = 1; n++; next }
  { if ($0 !~ /^[ACGTN]+$/) { print "non-ACGTN sequence for " name > "/dev/stderr"; bad = 1 }
    len[length($0)]++; bases += length($0) }
  END {
    if (bad) exit 1
    if (n == 0) { print "no probes in fasta" > "/dev/stderr"; exit 1 }
    lengths = ""; kinds = 0
    for (l in len) { sep = (kinds++ ? ", " : ""); lengths = lengths sep l " bp x " len[l] }
    printf "    %d probes, %d bases, lengths: %s\n", n, bases, lengths
    if (kinds > 1) print "    note: probes are not all one length; params.read_len assumes they are"
  }
' "$PROBES_FA"

awk -F'\t' 'NR > 1 { if (!($2 in g)) genes++; g[$2]++ }
  END { multi = 0; for (k in g) if (g[k] > 1) multi++
        printf "    %d gene symbols, %d with more than one probe\n", genes, multi }' "$PROBE2GENE"

# --- hisat2 index -----------------------------------------------------------------------
echo "==> hisat2-build"
hisat2-build -p "$THREADS" "$PROBES_FA" "$OUTDIR/hisat2/probes" > "$OUTDIR/hisat2-build.log" 2>&1
