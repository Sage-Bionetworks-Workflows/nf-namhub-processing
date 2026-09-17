#!/usr/bin/env Rscript
#
# EPA's per-sample TempO-Seq QC metrics and flag, probes summed to genes, and one MultiQC table.
#
# The bulk counterpart of cell_qc.R: that script counts cells against a lab's thresholds, this one
# scores a sample against EPA's, from CompTox-httrpl's httrlib/R/qc.R. TAMU's published gate is the
# first two of its steps. Metrics and flag order follow httrpl's countStats(), countGini() and
# countQCflag():
#
#   n_reads       reads into the aligner: "Total reads" in hisat2's --new-summary (fastp drops none)
#   n_reads_mapd  alignments counted to a probe after the MAPQ floor: the sum of the count table
#   mapd_frac     n_reads_mapd / n_reads
#   n_cov5        probes with 5 or more reads
#   n_sig80       fewest probes that together carry more than 80% of mapped reads
#   top10_prop    share of mapped reads in the 10 highest-count probes
#   gini_coef     Gini coefficient over every probe in the panel, zeros included
#
# The flag is the first entry of qc_flags whose threshold the sample misses, or OK. It is reported,
# never enforced: every sample gets a row and a gene count table.
#
# One departure, on the maintainer's decision: min_n_sig80 and min_n_cov5 count probes on EPA's
# 21,111-probe panel, so they are scaled by panel size before being applied. thresholds/epa-httr.yml
# says why; the table shows the applied values.
#
# Usage:
#   temposeq_qc.R --sample ID --counts FILE --hisat2-summary FILE --probe2gene FILE
#                 --thresholds FILE --outdir DIR
#
#   --counts          <sample>.probe_counts.tsv from temposeq_count.sh: every probe, zeros included
#   --hisat2-summary  <sample>.hisat2.summary.txt from the same run, for n_reads
#   --probe2gene      probe2gene.tsv from build_probe_ref.sh
#
# Outputs, under --outdir:
#   <sample>_temposeq_qc_mqc.tsv   MultiQC custom-content table, one row; samples merge on the id
#   <sample>.gene_counts.tsv       gene_symbol, count: probes summed per gene
#
# Base R only. httrpl takes the Gini coefficient from reldist, which pulls in rstan; its nine-line
# gini() is reproduced below instead.

# ---------------------------------------------------------------------------- arguments ----

parse_args <- function(argv) {
  out <- list()
  i <- 1
  while (i <= length(argv)) {
    key <- sub("^--", "", argv[i])
    out[[key]] <- argv[i + 1]
    i <- i + 2
  }
  out
}

args <- parse_args(commandArgs(trailingOnly = TRUE))
for (required in c("sample", "counts", "hisat2-summary", "probe2gene", "thresholds", "outdir")) {
  if (is.null(args[[required]])) stop("missing --", required)
}

# ---------------------------------------------------------------------------- thresholds ----

# Flat `key: value` with # comments, as in cell_qc.R, except that qc_flags is a list of names,
# so values stay strings here and numbers are converted where they are used.
read_thresholds <- function(path) {
  lines <- readLines(path)
  lines <- sub("#.*$", "", lines)
  lines <- lines[grepl(":", lines, fixed = TRUE)]
  keys <- trimws(sub(":.*$", "", lines))
  vals <- trimws(sub("^[^:]*:", "", lines))
  setNames(as.list(vals), keys)
}

raw <- read_thresholds(args$thresholds)
numeric_keys <- c("min_mapd_frac", "min_n_reads_mapd", "min_n_sig80", "min_n_cov5",
                  "max_top10_prop", "max_gini_coef", "reference_panel_size")
missing_keys <- setdiff(c(numeric_keys, "qc_flags"), names(raw))
if (length(missing_keys) > 0) stop("thresholds file lacks: ", paste(missing_keys, collapse = ", "))
thresholds <- lapply(raw[numeric_keys], as.numeric)
qc_flags <- trimws(strsplit(raw$qc_flags, ",", fixed = TRUE)[[1]])

known_flags <- c("LOW_MAPD_FRAC", "LOW_READS", "LOW_NSIG80", "LOW_NCOV5", "HIGH_TOP10", "HIGH_GINI")
unknown <- setdiff(qc_flags, known_flags)
if (length(unknown) > 0) stop("unknown qc_flags: ", paste(unknown, collapse = ", "))

# ---------------------------------------------------------------------------- inputs ----

counts_table <- read.delim(args$counts, stringsAsFactors = FALSE, colClasses = c("character", "numeric"))
if (!identical(colnames(counts_table), c("probe_id", "count"))) {
  stop(args$counts, " is not a temposeq_count.sh table (want columns probe_id, count)")
}
counts <- setNames(counts_table$count, counts_table$probe_id)
if (anyDuplicated(names(counts))) stop(args$counts, " lists a probe more than once")

probe2gene <- read.delim(args$probe2gene, stringsAsFactors = FALSE, colClasses = "character")

# The count table and the map must describe the same panel. A mismatch means the counts were made
# against a different reference than the map, and the gene table would silently drop reads.
not_in_map <- setdiff(names(counts), probe2gene$probe_id)
not_counted <- setdiff(probe2gene$probe_id, names(counts))
if (length(not_in_map) > 0 || length(not_counted) > 0) {
  stop("counts and probe2gene disagree: ", length(not_in_map), " counted probes are not in the map, ",
       length(not_counted), " mapped probes are not in the counts. Same reference for both?")
}

# hisat2's --new-summary carries a "Total reads: <N>" line. fastp runs with filtering disabled, so
# N is the sample's read count as sequenced.
summary_lines <- readLines(args[["hisat2-summary"]])
reads_line <- grep("^\\s*Total reads: [0-9]+\\s*$", summary_lines, value = TRUE)
if (length(reads_line) != 1) stop("no read total in ", args[["hisat2-summary"]])
n_reads <- as.numeric(sub("^\\s*Total reads: ", "", reads_line))

panel_size <- length(counts)

# ---------------------------------------------------------------------------- metrics ----

n_reads_mapd <- sum(counts)
mapd_frac <- if (n_reads > 0) n_reads_mapd / n_reads else 0

n_cov5 <- sum(counts >= 5)

nonzero <- sort(unname(counts[counts > 0]), decreasing = TRUE)
cum_prop <- cumsum(nonzero) / sum(nonzero)

# httrpl: min(which(cumProp > 0.8)). With no mapped reads there is no signal to carry.
n_sig80 <- if (n_reads_mapd > 0) min(which(cum_prop > 0.8)) else 0

# httrpl takes cumProp[10], which is NA when fewer than ten probes have reads. Those ten-or-fewer
# probes carry everything, so the share is 1.
top10_prop <- if (n_reads_mapd == 0) NA_real_ else cum_prop[min(10, length(cum_prop))]

# reldist::gini 1.7-2, unweighted. httrpl pads the vector with zeros to the panel size before
# calling it; idxstats already lists every probe, so no padding is needed here.
gini <- function(x) {
  x <- sort(x)
  p <- seq_along(x) / length(x)
  nu <- cumsum(x)
  n <- length(nu)
  nu <- nu / nu[n]
  sum(nu[-1] * p[-n]) - sum(nu[-n] * p[-1])
}
gini_coef <- if (n_reads_mapd > 0) gini(counts) else NA_real_

# ---------------------------------------------------------------------------- flag ----

# The panel-size scaling. Rounded, because both metrics are whole numbers of probes.
scale <- panel_size / thresholds$reference_panel_size
applied_n_sig80 <- round(thresholds$min_n_sig80 * scale)
applied_n_cov5 <- round(thresholds$min_n_cov5 * scale)
if (panel_size != thresholds$reference_panel_size) {
  message(sprintf("note: %d-probe panel against thresholds calibrated on %d; min_n_sig80 %g -> %g, min_n_cov5 %g -> %g",
                  panel_size, thresholds$reference_panel_size,
                  thresholds$min_n_sig80, applied_n_sig80, thresholds$min_n_cov5, applied_n_cov5))
}

# NA (no mapped reads) is never a hit on its own; LOW_READS catches that sample first.
hits <- c(
  LOW_MAPD_FRAC = mapd_frac < thresholds$min_mapd_frac,
  LOW_READS     = n_reads_mapd < thresholds$min_n_reads_mapd,
  LOW_NSIG80    = n_sig80 < applied_n_sig80,
  LOW_NCOV5     = n_cov5 < applied_n_cov5,
  HIGH_TOP10    = isTRUE(top10_prop > thresholds$max_top10_prop),
  HIGH_GINI     = isTRUE(gini_coef > thresholds$max_gini_coef)
)
first_hit <- qc_flags[hits[qc_flags]]
qc_flag <- if (length(first_hit) > 0) first_hit[1] else "OK"

# ---------------------------------------------------------------------------- genes ----

# Sum a gene's probes. Most genes on the panel have one; a few have up to five.
gene_of <- setNames(probe2gene$gene_symbol, probe2gene$probe_id)[names(counts)]
if (any(is.na(gene_of) | gene_of == "")) stop("probe2gene has probes with no gene symbol")
gene_counts <- tapply(counts, gene_of, sum)

dir.create(args$outdir, showWarnings = FALSE, recursive = TRUE)
gene_path <- file.path(args$outdir, paste0(args$sample, ".gene_counts.tsv"))
write.table(data.frame(gene_symbol = names(gene_counts), count = as.vector(gene_counts)),
            gene_path, sep = "\t", quote = FALSE, row.names = FALSE)

# ---------------------------------------------------------------------------- output ----

out_path <- file.path(args$outdir, paste0(args$sample, "_temposeq_qc_mqc.tsv"))

header <- c(
  "# id: 'temposeq_qc'",
  "# section_name: 'TempO-Seq QC against EPA defaults'",
  paste0("# description: 'EPA CompTox-httrpl per-sample metrics and QC flag, against ",
         basename(args$thresholds),
         ". The flag is the first threshold missed, in httrpl priority order, and is reported, ",
         "not enforced. min_n_sig80 and min_n_cov5 are scaled from the ",
         thresholds$reference_panel_size, "-probe panel EPA set them on to this panel; the ",
         "applied values are in the last two columns.'"),
  "# plot_type: 'table'",
  "# pconfig:",
  "#     id: 'temposeq_qc_table'",
  "#     namespace: 'TempO-Seq QC'",
  "# headers:",
  "#     n_reads:",
  "#         description: 'Reads into the aligner'",
  "#         format: '{:,.0f}'",
  "#     n_reads_mapd:",
  "#         description: 'Alignments counted to a probe, after the MAPQ floor'",
  "#         format: '{:,.0f}'",
  "#     mapd_frac:",
  "#         description: 'n_reads_mapd / n_reads; flag LOW_MAPD_FRAC below min_mapd_frac'",
  "#         format: '{:,.3f}'",
  "#     n_cov5:",
  "#         description: 'Probes with 5 or more reads; flag LOW_NCOV5'",
  "#         format: '{:,.0f}'",
  "#     n_sig80:",
  "#         description: 'Fewest probes carrying 80% of mapped reads; flag LOW_NSIG80'",
  "#         format: '{:,.0f}'",
  "#     top10_prop:",
  "#         description: 'Share of mapped reads in the top 10 probes; HIGH_TOP10 is off by default'",
  "#         format: '{:,.3f}'",
  "#     gini_coef:",
  "#         description: 'Gini coefficient of counts across the whole panel; flag HIGH_GINI'",
  "#         format: '{:,.3f}'",
  "#     qc_flag:",
  "#         description: 'First threshold missed, or OK. Reported, not enforced'",
  "#     panel_probes:",
  "#         description: 'Probes in the reference'",
  "#         format: '{:,.0f}'",
  "#     min_n_sig80_applied:",
  "#         description: 'min_n_sig80 scaled to this panel'",
  "#         format: '{:,.0f}'",
  "#     min_n_cov5_applied:",
  "#         description: 'min_n_cov5 scaled to this panel'",
  "#         format: '{:,.0f}'"
)

row <- data.frame(
  Sample               = args$sample,
  n_reads              = n_reads,
  n_reads_mapd         = n_reads_mapd,
  mapd_frac            = round(mapd_frac, 4),
  n_cov5               = n_cov5,
  n_sig80              = n_sig80,
  top10_prop           = round(top10_prop, 4),
  gini_coef            = round(gini_coef, 4),
  qc_flag              = qc_flag,
  panel_probes         = panel_size,
  min_n_sig80_applied  = applied_n_sig80,
  min_n_cov5_applied   = applied_n_cov5,
  check.names = FALSE,
  stringsAsFactors = FALSE
)

writeLines(
  c(header,
    paste(colnames(row), collapse = "\t"),
    paste(vapply(row, function(x) format(x, scientific = FALSE, trim = TRUE), ""), collapse = "\t")),
  out_path
)

message("wrote ", out_path)
message("wrote ", gene_path, " (", length(gene_counts), " genes)")
print(row)
