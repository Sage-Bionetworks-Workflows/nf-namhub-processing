#!/usr/bin/env Rscript
#
# Count cells against the submitting lab's per-cell thresholds and write one MultiQC table.
#
# No pipeline applies a lab's own thresholds: nf-core/scrnaseq stops at a count matrix, and the five
# numbers in thresholds/jachim-2026.yml are what the lab did next. This reads the matrix the lab
# filtered on (Cell Ranger's filtered_feature_bc_matrix; the lab did no ambient-correction step),
# computes the three RNA metrics and, given an ATAC fragments file, the two ATAC metrics with
# Signac. It writes a count table and no filtered object, because nothing downstream consumes one.
#
# Usage:
#   cell_qc.R --sample ID --assay LABEL --matrix DIR --thresholds FILE --outdir DIR
#             [--fragments atac_fragments.tsv.gz --gtf genes.gtf]
#
#   --matrix      a filtered_feature_bc_matrix directory (barcodes/features/matrix, gzipped or not).
#                 Not the .h5: reading MTX keeps the dependency list to Signac.
#   --fragments   Cell Ranger ARC's atac_fragments.tsv.gz, with its .tbi beside it. Adds nucleosome
#                 signal and TSS enrichment; without it those columns stay blank (scRNA-seq).
#   --gtf         needed only with --fragments, to place transcription start sites. May be gzipped.
#
# Output: <outdir>/<sample>_cell_qc_mqc.tsv, a MultiQC custom-content table with one row. Several
# samples' files merge into one section because they share an id.
#
# Signac's container brings SeuratObject, GenomicRanges and Matrix, which is everything used here.

suppressPackageStartupMessages({
  library(Matrix)
})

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
for (required in c("sample", "assay", "matrix", "thresholds", "outdir")) {
  if (is.null(args[[required]])) stop("missing --", required)
}

# ---------------------------------------------------------------------------- thresholds ----

# thresholds/jachim-2026.yml is flat `key: value` with # comments, so it is read here rather
# than pulling in an R YAML package. If the file ever grows nesting, this has to grow too.
read_thresholds <- function(path) {
  lines <- readLines(path)
  lines <- sub("#.*$", "", lines)
  lines <- lines[grepl(":", lines, fixed = TRUE)]
  keys <- trimws(sub(":.*$", "", lines))
  vals <- as.numeric(trimws(sub("^[^:]*:", "", lines)))
  setNames(as.list(vals), keys)
}

thresholds <- read_thresholds(args$thresholds)

# ---------------------------------------------------------------------------- matrix ----

# Cell Ranger writes these gzipped; older output and hand-made fixtures do not.
find_file <- function(dir, base) {
  for (candidate in file.path(dir, c(paste0(base, ".gz"), base))) {
    if (file.exists(candidate)) return(candidate)
  }
  stop("no ", base, " in ", dir)
}

read_10x <- function(dir) {
  counts <- readMM(find_file(dir, "matrix.mtx"))
  features <- read.delim(find_file(dir, "features.tsv"), header = FALSE,
                         stringsAsFactors = FALSE)
  barcodes <- readLines(find_file(dir, "barcodes.tsv"))
  colnames(counts) <- barcodes
  rownames(counts) <- features[[1]]
  list(
    counts = as(counts, "CsparseMatrix"),
    # columns are id, name, type; ARC output carries "Gene Expression" and "Peaks" rows together
    id = features[[1]],
    name = if (ncol(features) >= 2) features[[2]] else features[[1]],
    type = if (ncol(features) >= 3) features[[3]] else "Gene Expression"
  )
}

mat <- read_10x(args$matrix)

is_gex <- mat$type == "Gene Expression"
gex <- mat$counts[is_gex, , drop = FALSE]
gex_names <- mat$name[is_gex]

cells <- colnames(gex)
n_cells <- length(cells)
if (n_cells == 0) message("note: the filtered matrix has no cells; the table will be all zeros")

# ---------------------------------------------------------------------------- RNA metrics ----

genes <- Matrix::colSums(gex > 0)
umis <- Matrix::colSums(gex)

# log10(genes)/log10(UMIs) is undefined at one UMI and meaningless below a handful; those cells
# are counted as failing complexity, which is what a threshold of 0.7 would do anyway.
complexity <- ifelse(umis > 1, log10(genes) / log10(umis), 0)

mito_rows <- grepl("^MT-", gex_names, ignore.case = TRUE)
pct_mito <- if (any(mito_rows)) {
  100 * Matrix::colSums(gex[mito_rows, , drop = FALSE]) / pmax(umis, 1)
} else {
  # A reference without the mitochondrial genome reads 0% mito for every cell, so the mito filter
  # never fires.
  message("note: no MT- genes in this reference; mitochondrial fraction is 0 for every cell")
  rep(0, n_cells)
}

# ---------------------------------------------------------------------------- ATAC metrics ----

nucleosome <- rep(NA_real_, n_cells)
tss <- rep(NA_real_, n_cells)
have_atac <- !is.null(args$fragments)

if (have_atac) {
  if (is.null(args$gtf)) stop("--fragments needs --gtf, to place transcription start sites")
  suppressPackageStartupMessages({
    library(Signac)
    library(SeuratObject)
    library(GenomicRanges)
  })

  peaks <- mat$counts[mat$type == "Peaks", , drop = FALSE]
  if (nrow(peaks) == 0) stop("--fragments given but the matrix has no Peaks features")

  # ARC names peak features "contig:start-end".
  chrom <- CreateChromatinAssay(
    counts = peaks,
    sep = c(":", "-"),
    fragments = args$fragments,
    min.cells = 0,
    min.features = 0
  )
  obj <- CreateSeuratObject(chrom, assay = "ATAC")

  # One TSS per gene, strand-aware. Reading the GTF directly avoids rtracklayer.
  gtf <- read.delim(args$gtf, header = FALSE, comment.char = "#", stringsAsFactors = FALSE)
  gtf <- gtf[gtf[[3]] == "gene", ]
  starts <- ifelse(gtf[[7]] == "+", gtf[[4]], gtf[[5]])
  tss_positions <- GRanges(
    seqnames = gtf[[1]],
    ranges = IRanges(start = starts, width = 1),
    strand = gtf[[7]]
  )

  obj <- NucleosomeSignal(obj)
  obj <- TSSEnrichment(obj, tss.positions = tss_positions, fast = TRUE)

  nucleosome <- obj$nucleosome_signal[cells]
  tss <- obj$TSS.enrichment[cells]
}

# ---------------------------------------------------------------------------- verdicts ----

# A cell is kept when every applicable criterion holds. NA counts as a failure for nothing:
# when a metric was not computed its filter does not apply.
fails <- list(
  genes       = genes <= thresholds$min_genes,
  complexity  = complexity <= thresholds$min_log10_genes_per_umi,
  mito        = pct_mito >= thresholds$max_pct_mito,
  nucleosome  = if (have_atac) nucleosome >= thresholds$max_nucleosome_signal else rep(FALSE, n_cells),
  tss         = if (have_atac) tss <= thresholds$min_tss_enrichment else rep(FALSE, n_cells)
)
fails <- lapply(fails, function(x) { x[is.na(x)] <- FALSE; x })

kept <- !Reduce(`|`, fails)
blank <- function(x) if (have_atac) sum(x) else ""

# ---------------------------------------------------------------------------- output ----

dir.create(args$outdir, showWarnings = FALSE, recursive = TRUE)
out_path <- file.path(args$outdir, paste0(args$sample, "_cell_qc_mqc.tsv"))

header <- c(
  "# id: 'cell_qc'",
  "# section_name: 'Per-cell QC against the lab thresholds'",
  paste0("# description: 'Cells in the Cell Ranger filtered matrix counted against ",
         basename(args$thresholds),
         ". Each fail column is counted independently, so they overlap; Cells out is the ",
         "number passing every applicable criterion. Blank ATAC columns mean no fragments ",
         "file was given.'"),
  "# plot_type: 'table'",
  "# pconfig:",
  "#     id: 'cell_qc_table'",
  "#     namespace: 'Cell QC'"
)

row <- data.frame(
  Sample              = args$sample,
  Assay               = args$assay,
  `Cells in`          = n_cells,
  `Fail genes`        = sum(fails$genes),
  `Fail complexity`   = sum(fails$complexity),
  `Fail mito`         = sum(fails$mito),
  `Fail nucleosome`   = blank(fails$nucleosome),
  `Fail TSS`          = blank(fails$tss),
  `Cells out`         = sum(kept),
  check.names = FALSE,
  stringsAsFactors = FALSE
)

writeLines(
  c(header,
    paste(colnames(row), collapse = "\t"),
    paste(unlist(lapply(row, as.character)), collapse = "\t")),
  out_path
)

message("wrote ", out_path)
print(row)
