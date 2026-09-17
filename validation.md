# Validation: the full-data effort, specified and not run

Nothing in this file has been run. This repository's runs are configured for Seqera on nf-core test profiles and on the lab's full data from Synapse. Running them proves the pipelines execute and the report fills, and is not enough to say a number is right.
This file is the spec for the separate effort that would say so.

Each comparison takes the full-data run of its assay: the params in `params/`, the samplesheet in `samplesheets/`, the full GRCh38 references, launched as README.md describes.

## Decide the reference first

The lab ran **GRCh37/hg19** for its bulk recipes and **GRCh38** for its 10x recipes. Sage's
default, and this repository's, is GRCh38 throughout. So every bulk comparison below is
cross-assembly unless something changes, and that is a decision, not a detail:

- **Compare on GRCh38 and accept the offset.** Correlations against the lab's deposited values
  will be good but not exact, and the residual is a mix of assembly, annotation release and
  pipeline. Cheapest, and it answers the question actually being asked — can Sage's stack stand
  in? — rather than the question of whether two runs of the same tool agree.
- **Run the bulk comparisons a second time on GRCh37** to separate assembly from everything else.
  Roughly doubles the bulk compute and needs a GRCh37 reference on the project bucket.

Whichever is chosen, say so in the comparison's write-up. A correlation reported without the
assembly it was computed on is not interpretable.

## The five comparisons

| Assay | Full-data source | Compare against | Notes |
|---|---|---|---|
| Bulk RNA-seq | GSE260927 if it deposits `quant.sf`; otherwise GSE195688 | Per-sample TPM correlation against the deposited `quant.sf`, or gene-level correlation against the series normalized counts | GSE260927 has not been checked for what it deposits. Do that first: a deposited `quant.sf` makes this a direct tool-to-tool comparison, and its absence makes it a comparison against DESeq2-normalized counts, which is much weaker. |
| Bulk ATAC-seq | GSE195688 human ATAC, 6 samples | Peak overlap against the deposited per-replicate narrowPeak files and the pooled IDR BEDs | The pooled files are named `threshold0.01` while the recorded IDR command reads 0.05; the paper resolves it as 0.01 above 100k peaks. Compare against both if the count is near that boundary. The consensus peak set is not IDR, so expect the overlap to be partial by construction, not by error. |
| scRNA-seq | GSE267139, 25 samples | Called-barcode overlap and per-cell UMI correlation against the deposited Cell Ranger matrices | The deposit is matrices only, so this compares cell calling and counting, not QC. 23 of the 25 samples are the hPSC timecourse; the two fetal ones are the closest match to the Multiome fixture. |
| Multiome | GSE260926, E59 and E72 | Supplemental Dataset 10's ARC metrics, and post-filter nuclei counts of 5,056 (E59) and 13,734 (E72) | One of two comparisons here that test QC rather than counting (TempO-Seq's `qc_hash` is the other), because the lab published both its ARC summary and the nuclei surviving its five thresholds. |
| TempO-Seq | GSE268877, 23 samples; GSE300171, human subset | Gene-level count correlation against the deposited `normcounts.csv`; for GSE300171, the samples flagged here against the deposited `qc_hash_human` list of samples TAMU passed | The one comparison that needs no genome: the `temposeq` entry builds its 150 kB probe reference on every run, so this is the cheapest of the five. Two things differ by construction and should be named in the write-up: the GSE105050 manifest for TAMU's undeposited S1500+ one, and EPA's depth floor for whichever of TAMU's three the series used. The `qc_hash` comparison is the only place in the cohort where a QC *decision* can be checked rather than a count, and `min_n_reads_mapd` has to be set to that series' floor first or the comparison measures the threshold, not the pipeline. |

## What counts as agreement

No thresholds are set here, on purpose: the numbers should be looked at before a bar is drawn.
What the effort should produce is a short table per assay giving the statistic, the value, and
what differs between the two runs — assembly, annotation release, tool version, and for ATAC the
reproducibility filter. The Multiome nuclei counts are the one place an exact target exists, and
even there a few percent either way says the recipe transferred, not that it failed.

## What this cannot test

- **The RIN gate.** The lab's only bulk QC decision was made at the bench and is not in the reads.
- **The scRNA-seq thresholds.** The lab published none for GSE267139. `cell_qc.R` applies the
  same lab's Multiome thresholds to it, which is a transfer nobody has validated.
- **Doublets and ambient RNA.** No deposit records either, for any series, so the steps a
  standardized pipeline would add cannot be checked against anything the lab did.
