# Plan: standardized sequencing QC on Sage's existing Nextflow stack

A proof of concept. It will probably never reach production, and if it does it will look
different. The question behind it: **how much of the QC one submitting lab (BWH) did by hand can
be reproduced with pipelines Sage already runs, with nf-core, or with other existing tools?** This
plan covers that pipeline configuration and its glue, run on Sage's Seqera Platform: smoke-tested
on nf-core test profiles, then run on the lab's full public human data, staged from Synapse.
Comparing those runs against the lab's published numbers is a separate effort and not part of this
plan. Every
choice favors an existing component over new code, and the new code it does ask for is small and
named.

Starting point: the memo on how BWH
quality-controlled its deposits. Phases 0 to 5 are scoped to that one center. Phase 6 comes
from the cross-center survey, which asked the same
question of six centers; it covers an assay BWH does not run at all, so "the lab" below means BWH
everywhere except in that phase. Evidence for every claim about Sage tooling:
the surveys of what Sage and nf-core already run and of what Sage has written down.

Human data only. The lab's mouse deposits (the two mouse ATAC records in GSE195688, and all of
GSE272888) are not run and not compared against.

## What the surveys settle

- **Bulk RNA-seq and 10x scRNA-seq are already wired at Sage.** The Airflow DAG factory in
  `orca-recipes` launches `nf-core/rnaseq` and `nf-core/scrnaseq` (with Cell Ranger and
  CellBender) for NTAP. This plan uses the same pipelines with params that mirror those entries,
  on the same Seqera Platform under `-profile sage`.
- **Nothing at Sage or nf-core covers single-cell ATAC.** `nf-core/scrnaseq`'s Cell Ranger ARC
  path does the counting for Multiome; per-nucleus ATAC QC is new code wherever it goes. That is
  why it is last and smallest.
- **MultiQC is the consolidation layer.** Every pipeline here emits one, and MultiQC accepts any
  number of output directories plus custom-content tables in one run. The cross-assay report is a
  configuration, not a system.
- **The samplesheet is the interface.** Use each pipeline's samplesheet format unchanged.
- **Nothing at Sage or nf-core covers targeted probe sequencing.** TempO-Seq maps reads to a probe
  panel rather than a genome, so no nf-core pipeline has the right shape. Phase 6 follows EPA's
  reference implementation with four processes in this repository's pipeline; see that phase.

## What the BWH memo asks a pipeline to reproduce

| Assay | The lab's recipe | The pipeline that approximates it |
|---|---|---|
| Bulk RNA-seq | Salmon with `--gcBias --validateMappings --numBootstraps 100` (the timecourse batch ran STAR first), tximport, DESeq2; RIN gate at the bench | `nf-core/rnaseq` on its default STAR+Salmon route, the lab's flags through `--extra_salmon_quant_args`. The bias flags are **not** pipeline defaults. The RIN gate has no counterpart in the reads. |
| Bulk ATAC-seq (human) | Bowtie2; picard duplicates; MACS2 `-f BAMPE --nolambda`; IDR at 0.05 (0.01 above 100k peaks); no blacklist | `nf-core/atacseq` 2.1.2 with `--aligner bowtie2`. Its consensus peak set stands in for IDR. It adds a blacklist filter the lab did not apply. |
| 10x Multiome | Cell Ranger ARC 2.0.0 on GRCh38; keep nuclei with genes > 1,000, log10(genes)/log10(UMIs) > 0.7, mito < 20%, nucleosome signal < 2, TSS enrichment > 1; no doublet or ambient step | `nf-core/scrnaseq --aligner cellrangerarc` for counting, then one R script, the `cell_qc` entry, that computes the five metrics as the lab did (Signac for the ATAC two) and counts nuclei against the thresholds. |
| scRNA-seq | "The Cell Ranger pipeline was used"; nothing else stated | `nf-core/scrnaseq --aligner cellranger`, then the same `cell_qc` entry on the RNA-side thresholds. |

Bulk ATAC is in scope because Incoming E carries 6 human ATAC samples.

The memo's own conclusions carry over: bulk needs no discovery, the Multiome recipe is
reproducible on paper, and the 10x summary table is the artifact to ask a lab for.

## Runtime

Sage's Seqera Platform, in the `complementaire-project` workspace, under `-profile sage`. That
profile, from nf-core/configs, points `igenomes_base` at `s3://sage-igenomes/igenomes` and caps a
task at 128 GB and 32 CPUs, which covers STAR on the full genome and Cell Ranger ARC.

- **Full references.** Bulk runs use GRCh38 from `s3://sage-igenomes`: the explicit fasta, GTF,
  gene BED and STAR index paths Sage's NTAP rnaseq entry uses, and the atacseq `GRCh38` genome
  key. The Cell Ranger run reads `refdata-gex-GRCh38-2020-A` in place from NTAP's bucket, the
  same path NTAP's own scrnaseq entry uses. `refdata-cellranger-arc-GRCh38-2020-A-2.0.0` exists in
  no Sage workspace and is unpacked once onto this workspace's bucket.
- **Inputs are FASTQs converted from SRA.** The deposits are public in SRA, which serves a run as
  a `.sra` container. nf-sra2fastq reads those containers where they sit on NCBI's
  `sra-pub-run-odp`, checks every FASTQ it writes against the container's own read and base counts,
  and publishes to the workspace bucket; synindex then registers the FASTQs in Synapse, which holds
  the record of what each run consumed. The containers are transport: nothing copies, keeps or
  indexes them. Each nf-core run, and the `temposeq` entry, reads a samplesheet of those FASTQs'
  bucket paths. The `cell_qc` and `report` entries read earlier runs' outputs instead.
- **Launch.** By hand from the Launchpad or `tw launch` first, then from an `orca-recipes`
  DAG-factory entry, which runs SYNSTAGE, the pipeline, synindex and provenance in one DAG.
  running.md has the steps.

## Development data

Two kinds of data, both on Seqera. nf-core test profiles come first wherever one exists: `rnaseq`,
`atacseq`, `scrnaseq` with Cell Ranger, `scrnaseq` with Cell Ranger ARC on the inputs its own ARC
test uses, and `scdownstream`. This repository's pipeline has a `test` profile of stub fixtures,
which CI runs on every entry. Then the lab's own deposits, whole, from Synapse:

| Source | Accession | Runs | Exercises |
|---|---|---|---|
| Incoming E | GSE195688 | two human BMP ATAC replicates, SRR17818474 and SRR17818473; one human RNA library across four lanes, SRR17818510 to SRR17818513 | `atacseq` (including its consensus peaks, which need two replicates) and `rnaseq`, including its lane merging |
| Multiome, human fetal | GSE260926 | the E59 GEX and ATAC libraries, two lanes each, SRR28237197 to SRR28237200 | the Cell Ranger ARC path, `cell_qc` on all five metrics |
| scRNA-seq, human | GSE267139 | the E59 epiphysis library, SRR28982099 | the Cell Ranger path, `cell_qc` on the RNA metrics |
| TempO-Seq, TAMU | GSE268877 | three of 23 samples, one per cell source, two lanes each | the `temposeq` entry |

The first real input is the ATAC pair, whose converted FASTQs are indexed into Synapse folder
`syn78578643`. The chemistry of each 10x run is read from its record, not assumed: GSE267139 is
10x 3' v3 (16 bp barcode, 12 bp UMI) with a 150 bp barcode read. ENA's FASTQs for GSE260926 drop
the 24 bp ATAC barcode read, which is why every source is converted from SRA's normalized objects:
they keep all four reads. Conversion publishes each 10x library under the file names the Cell
Ranger ARC path parses.

## Deliverables

- **Params, samplesheets and DAG-factory entries** for each run: `params/`, `samplesheets/` and
  `orca-recipes/namhub_processing_configs.yaml`. A params file carries the science params a DAG-factory
  entry does, so each entry is the params file plus the factory's own keys, and is what a pull
  request to `orca-recipes` adds once the run has completed by hand.
- **This repository's pipeline**: `main.nf`, one process per step under `modules/local/`,
  `nextflow_schema.json`, the `test` profile and CI, running the four scripts in `bin/` listed per
  phase. Its interface is under Decisions.
- **`multiqc/multiqc_config.yml`**: the cross-assay report configuration, which the `report`
  entry runs.
- **The coverage table**, kept with the working notes outside the repository: one row per step
  in the lab's recipes (from the memo tables), saying which component covers it, and whether by
  design it *matches* (same tool and settings), *approximates* (different tool, same intent), is
  *not covered*, or is *added* (a step the lab did not do). Each phase fills in its rows.

## Repository layout this plan produces

The layout is under Decisions, in *What follows from them*. `thresholds/jachim-2026.yml` holds
the lab's five per-nucleus thresholds and `thresholds/epa-httr.yml` EPA's six TempO-Seq QC flag
defaults (phase 6).

## Phases

### Phase 0: workspace, pipeline scaffold, references and inputs

1. **Workspace.** Launch rights in `complementaire-project` and a `SYNAPSE_AUTH_TOKEN` workspace
   secret. Confirm the runtime: `nf-core/scrnaseq -r 4.2.0 -profile test,sage` completes on Seqera.
2. **Pipeline scaffold.** `main.nf` choosing a workflow by `params.entry`, `nextflow_schema.json`,
   the `test` profile with stub fixtures in `assets/test/`, and CI that stub-runs each entry and
   runs the pre-commit hooks.
3. **References.** Confirm cross-account read of NTAP's `refdata-gex-GRCh38-2020-A`, and unpack
   `refdata-cellranger-arc-GRCh38-2020-A-2.0.0` onto the workspace bucket. The bulk references are
   already in `s3://sage-igenomes`.
4. **Inputs.** Convert each source accession with nf-sra2fastq and index the FASTQs into Synapse.
   GSE195688 comes first: it fills both the ATAC and the RNA samplesheet.
5. `thresholds/jachim-2026.yml`: the five thresholds from the memo, nothing else.

Acceptance: a test profile completes on Seqera, CI's stub run of every entry passes, both 10x
references resolve from a run, and GSE195688 converts to checked FASTQs.

### Phase 1: scRNA-seq

The first priority, and the one where Sage's existing configuration does most of the work. The
fixture is dissociated cells, not nuclei. snRNA-seq is exercised by the Multiome GEX library in
phase 4.

1. **Run** `nf-core/scrnaseq -r 4.2.0 --aligner cellranger` with `protocol: 10XV3` and the
   `refdata-gex-GRCh38-2020-A` `cellranger_index`, mirroring the `ntap_add5_scrnaseq` entry on the
   current release. CellBender runs as in that entry. Run on the test profile, then on the
   GSE267139 library.
2. **Thresholds.** The `cell_qc` entry runs `bin/cell_qc.R`, which reads Cell Ranger's filtered matrix (the lab did no ambient
   step, so the checker reads the same matrix the lab filtered) and `thresholds/jachim-2026.yml`,
   computes genes, UMIs and mitochondrial fraction per cell, and writes one MultiQC custom-content
   TSV per sample: assay, cells in, cells failing each criterion, cells out. It writes no filtered
   object; nothing in this plan consumes one. The nucleosome and TSS columns are blank when no
   fragments file is given.

Acceptance: on the full library, a MultiQC report with Cell Ranger, CellBender and threshold
sections. The coverage table's scRNA-seq rows are filled in. Doublet detection
is recorded as *not covered*; the lab did not do it either (see the optional step in phase 5).

### Phase 2: bulk RNA-seq

1. **Run** `nf-core/rnaseq -r 3.26.0` on the default STAR+Salmon route with
   `--extra_salmon_quant_args '--gcBias --validateMappings --numBootstraps 100'`, the Incoming E
   flags. This is the route Sage runs and the one the lab's timecourse batch ran. Run on the
   test profile, then on the Incoming E RNA library.

Acceptance: the pipeline's MultiQC on the full library. Bulk samples get metrics and no pass or fail;
the lab's only bulk gate was RIN, which is not in the reads.

### Phase 3: bulk ATAC-seq

1. **Run** `nf-core/atacseq -r 2.1.2 --aligner bowtie2` on the `GRCh38` genome key, which brings
   the pipeline's ENCODE v3 blacklist, with `conf/macs2_nolambda.config` as config text. Run on the
   test profile and then on the two Incoming E replicates as one group, so the consensus peak set
   is produced.
2. **Record in the coverage table** which of the pipeline's MACS2 options express the lab's
   `-f BAMPE --nolambda` call, and that IDR is *not covered* and the blacklist is *added*.

Acceptance: the pipeline's MultiQC (ataqv, deepTools, peak counts, consensus peaks) on the two
replicates, and the coverage table's ATAC rows filled in.

### Phase 4: 10x Multiome

The only phase with new analysis code, and it is the ATAC half of the one script from phase 1.

1. **Count.** `nf-core/scrnaseq -r 4.2.0 --aligner cellrangerarc` runs `cellranger-arc count`
   2.0.2 in nf-core's published container against `refdata-cellranger-arc-GRCh38-2020-A-2.0.0`,
   from a samplesheet in the pipeline's ARC shape (`sample_type` and `fastq_barcode` columns). Run
   on the inputs the pipeline's own ARC test uses, then on the E59 GEX and ATAC libraries.
2. **Thresholds.** The `cell_qc` entry on the ARC filtered matrix plus `atac_fragments.tsv.gz`. With a
   fragments file it also computes nucleosome signal and TSS enrichment with Signac, current
   release, the metrics the lab's thresholds are on. It then applies all five filters and writes
   the same TSV as phase 1.
3. **Report.** MultiQC's Cell Ranger module does not parse ARC output. `summary.csv` is one wide
   row per library with the sample ID first, which MultiQC custom content can ingest as a table
   through `custom_data` and a search pattern in the config, with no script. If that parse turns
   out to need reshaping, a converter is the fallback and is recorded as new code.

Acceptance: on the E59 libraries, a report with ARC summary metrics and the threshold table.

snATAC-only libraries (no GEX) would use the same script over `cellranger-atac` output. No source
exercises that path, so it is not built.

### Phase 5: one report across assays

1. `multiqc/multiqc_config.yml`: title, sample-name cleaning rules, the ARC custom-content
   section, and section order (thresholds first, then per-assay tool sections). The `report`
   entry runs one `multiqc` over each run's MultiQC data from phases 1 to 4 and 6, the
   custom-content TSVs and the ARC `summary.csv`. MultiQC's
   own software-versions section records what was run; the threshold TSVs carry assay and
   cells in and out, so there is no separate metadata table.
2. Finish the coverage table.
3. **Optional stretch, after everything else is accepted:** doublet annotation on the scRNA-seq
   library with `nf-core/scdownstream`, pinned to a named dev commit, fed the Cell Ranger
   filtered h5 through a hand-written samplesheet with `ambient_correction` off, `doublet_detection
   scdblfinder`, `doublet_removal false` and the absolute per-sample filters at zero. The
   pipeline's own MAD-based QC stays on, so the doublet count is over the cells that QC keeps, not
   the ones `cell_qc` counted. The count joins the threshold TSV as one more column. Nothing else
   depends on it; if it does not run at the pinned commit, it stays *not covered*.

Acceptance: one report built from the full-data runs with every assay section present, plus a
complete coverage table.

### Phase 6: HTTr / TempO-Seq

From the cross-center survey.
TAMU is the only center that deposits this assay, its declared series are the largest in the cohort
(5,934 samples in GSE186121), and the recipe is the best specified of any assay surveyed.

**It is also the smallest run here.** Reads map to a fixed probe panel, so there is no genome, no
GTF and no large index: the whole reference is 2,982 probes of 50 bp, about 150 kB, which the
entry builds itself on every run.

#### What it follows

Two sources, and they agree. TAMU's papers and GEO records name *what* they ran; EPA's
`USEPA/CompTox-httrpl` is the maintained reference implementation of the same assay and names *how*.

- **Alignment and counting**, from httrpl's `alignAndCount`:
  `hisat2 -q --dta --no-spliced-alignment --trim3 N -x IDX -U FQ | samtools view -b -q Q | samtools sort | samtools idxstats`.
  Splicing off, multi-mappers dropped by the MAPQ filter, and `idxstats` over a probe reference *is*
  the per-probe count table. No featureCounts, no HTSeq, no GTF.
- **Per-sample QC**, from httrpl's `httrlib/R/qc.R`: `n_reads`, `n_reads_mapd`, `mapd_frac`,
  `n_cov5` (probes at 5 or more reads), `n_sig80` (probes carrying 80% of signal), `top10_prop`
  (share of reads in the top 10 probes), `gini_coef`, and a single `qc_flag` resolved in priority
  order.
- **TAMU's published gate is the first two of EPA's six flags.** "Uniquely mapped reads below 50%"
  is `min_mapd_frac = 0.5`; the total-count floor is `min_n_reads_mapd`, which EPA defaults to
  300,000 and TAMU has published at three different values across three deposits. So the *step* is
  an agency standard and the *numbers* are local, which is the general finding of the survey in its
  sharpest form.

#### Steps

1. **`PROBE_INDEX`, running `bin/build_probe_ref.sh`.** Fetch the probe manifest, write a probe
   FASTA, build the hisat2 index, and emit a probe-to-gene map. Output under the run's
   `reference/`. The manifest is public: GSE105050's supplementary
   `Human_Tox_Panel_TempO-Seq_Probe_manifest.csv.gz` is the seven-column BioSpyder format
   (`Probe_ID,Attenuation_Correction_Factor,Gene_Symbol,Probe_Sequence,Main_RefSeq,RefSeqs_Targeted,Distance_from_5_Prime_End_of_mRNA`),
   2,982 probes, every sequence exactly 50 bp. `Probe_ID` becomes the FASTA name and `Gene_Symbol`
   the aggregation key. Checked against the real file: all 2,982 `Probe_ID`s unique and safe as FASTA
   names, all sequences 50 bp and ACGT-only, 149,100 reference bases in total. They map to 2,733
   gene symbols, of which 222 carry more than one probe (five at most) — so probe-to-gene
   aggregation is a real step but touches 8% of genes, and TAMU's "2,582 unique genes evaluated"
   is this panel after their low-count filter. EPA also ships `humanWT_v1.2.fa` in `CompTox-httrpl` if a whole-transcriptome
   panel is ever needed; S1500+ is a subset, so the same script handles it.
2. **Inputs.** GSE268877, TAMU's 23-sample renal panel: single-end, 75 bp, human S1500+, two lanes
   per sample. One sample per cell source is enough. Whole runs, in Synapse, one samplesheet row
   per lane; every metric below depends on depth, and the libraries are only 2.4M to 12M reads.
3. **`FASTP` and `TEMPOSEQ_COUNT`, running `bin/temposeq_count.sh`.** Per sample: `fastp` with
   **adapter trimming disabled** and reads cut to 50 bp, then `hisat2 --no-spliced-alignment`,
   `samtools view -q`, sort, `idxstats`. Writes one per-probe count TSV and keeps the hisat2 log.

   *Adapter trimming is off on purpose* — the probe construct is the read, so a default adapter
   pass corrupts it. Any pipeline that trims adapters by default is wrong for this assay, which is
   the main reason `nf-core/rnaseq` is not reused here.

   *hisat2 with splicing disabled* is EPA's aligner and flag, so the counting step is httrpl's
   command. The MAPQ floor is the `mapq` param; httrpl's default of 60 keeps only hisat2's unique
   alignments.
4. **`TEMPOSEQ_QC`, running `bin/temposeq_qc.R`.** Reads the per-probe counts, the probe-to-gene map and
   `thresholds/epa-httr.yml`; computes the seven EPA metrics and the `qc_flag`; aggregates probes to
   genes; writes a gene-level count matrix and one MultiQC custom-content TSV per sample, in the
   same shape `bin/cell_qc.R` already writes. It is the bulk counterpart of that script and should
   read like it.
5. **`thresholds/epa-httr.yml`.** EPA's six defaults, named for their source the way
   `thresholds/jachim-2026.yml` is: `min_mapd_frac` 0.5, `min_n_reads_mapd` 300000,
   `min_n_sig80` 1000, `min_n_cov5` 5000, `max_top10_prop` 0.1, `max_gini_coef` 0.95.
6. **Report and coverage.** A MultiQC section for the TempO-Seq table, and the coverage rows
   the assay's section already lists as not covered.

**Nothing fails.** Per the settled decision in the memo, `qc_flag` is computed and reported, never
enforced: a flagged sample gets a row saying which threshold it hit and the run continues. This is
the one assay where a center does enforce, so the difference is deliberate and the coverage table says so.

Acceptance: the `temposeq` entry runs on Seqera on the three staged GSE268877 samples, and the
`report` entry shows a TempO-Seq section with the seven metrics and a flag per sample.

#### What is not built

- **EPA's httrpl itself.** It is the reference implementation and worth reading, but it is a MongoDB
  and Redis service orchestrated with Docker Compose, mixing R and Python. Adopting it would import
  a database and a service topology to get four shell commands and one R function. The commands and
  the thresholds are taken; the system is not.
- **`temposeqcount`** (House et al. 2017, `demis001/temposeqcount`), the pipeline both TAMU papers
  cite. Last commit February 2019, Python 2 era, paver-based, with a vendored `virtualenv` 15.1.0.
  Its stage documentation is the clearest description of the algorithm and is what the steps above
  follow; the package is not installable in any environment this repository targets.
- **`nf-core/rnaseq` against a probe reference.** It would run — a probe FASTA plus a synthetic GTF
  is a valid tiny genome — but it trims adapters by default, and its QC modules (RSeQC, Qualimap,
  dupRadar, rRNA rates, duplication) are all meaningless on a probe panel where every read on a
  probe is by construction a duplicate. It would also produce none of the seven metrics that are the
  point. Reuse here would be reuse of the wrong component.
- **Concentration-response modeling.** House et al. and TAMU's workflow papers both continue into
  points of departure. That is analysis past QC and is out of scope with everything else.

### Phase 7: tests

The stub runs prove the channels connect. Nothing proves a samplesheet is rejected for the right
reason, or that a QC metric is the number EPA defines. This phase adds both, and nothing else: no
end-to-end run on real data, which phase 6's launches already are.

The tests are in two layers because the code is. `main.nf` validates samplesheets in Groovy, which
is fast to test and has no containers. `bin/` computes the numbers, which needs the real container
and real input but not a real dataset.

#### What has to change in main.nf first

Validation is inline in the workflow bodies, and the entry workflows emit nothing, so no test can
reach it. It becomes named functions, called from the same place:

| Function | Takes | Returns | Lifted from |
|---|---|---|---|
| `cellQcSamples(rows)` | the samplesheet's rows | the `[meta, matrix, fragments, index]` list | `CELL_QC_ENTRY`'s `collect` block |
| `temposeqLanes(rows)` | the samplesheet's rows | `[[meta, fastqs], ...]`, lanes in row order | `TEMPOSEQ_ENTRY`'s `lanes` loop |
| `cellQcGtf(samples)` | that list | the GTF file, or empty when no row has fragments | `CELL_QC_ENTRY`'s `needsGtf` check |
| `reportPaths(rows)` | the samplesheet's rows | the staged path list | `REPORT_ENTRY`'s `collect` block |

`readSamplesheet`, `samplesheetPath` and `checkNames` are already functions and need no change.
The entry workflows keep their behaviour: each calls its function and passes the result to the same
processes.

#### Layer 1: samplesheet and entry validation

nf-test function tests against `main.nf`. No processes run, no containers are pulled; each test is
a function call with `params.input` set to a fixture. Each case drives every branch of one rule
rather than taking a row each, and asserts the error message names the offending row or column,
because an error that does not is as bad as none.

| Case | Covers |
|---|---|
| entry and output guards | `--entry` missing, `--entry` unknown, `--outdir` missing |
| samplesheet shape | `--input` missing, header-only file, a missing column named in the error |
| names | an illegal character, and a repeat where the column must be unique and where it may repeat |
| path resolution | relative against the samplesheet's directory, absolute unchanged, a URI unchanged, and a missing path named in the error |
| `cell_qc` row rules | unknown assay, multiome without fragments, scrnaseq with fragments, fragments without their `.tbi` |
| `cell_qc` GTF rule | required when a row has fragments, not required when none does |
| `temposeq` FASTQ rule | an extension that is not `.fastq.gz` or `.fq.gz` |
| `temposeq` lanes | rows sharing a sample group into one entry, their FASTQs in row order |
| `report` staging | a directory without `multiqc.parquet` is staged rather than stopping the run |

The lane case is the one worth writing first. Lane order decides how FASTP concatenates, and
nothing anywhere else would catch it changing.

`log.warn` does not reach `function.stdout` or `function.stderr` in an nf-test function test, so
where a rule warns rather than fails, the test asserts the run continues and the value is right,
not the wording of the warning.

#### Layer 2: the metrics

Process-level nf-test cases with real inputs, run in each process's own container, snapshotted.
These are the only tests that pull containers, and they are small enough to stay seconds each.

`TEMPOSEQ_QC` is the priority: seven metrics, a flag whose order matters, and a Gini coefficient
reimplemented from httrpl by hand.

| Case | Fixture | Asserts |
|---|---|---|
| every metric on a known panel | 20 probes, hand-computed counts | all seven metrics, each to its documented definition |
| Gini on a flat panel | every probe equal | `gini_coef` is 0 |
| Gini on a spike | one probe holds everything | `gini_coef` approaches 1 |
| flag order | a sample missing two thresholds | the flag is the *first* missed, not the last |
| flag OK | a sample clearing every threshold | `OK` |
| panel scaling | a panel smaller than EPA's 21,111 | `min_n_sig80` and `min_n_cov5` are scaled, and the table shows the applied values |
| genes | two probes on one gene | the gene's count is their sum |
| unmapped probe | a probe absent from `probe2gene` | behaves as the script documents, and does not silently drop reads |
| zero counts | an all-zero count table | no division by zero; the row is written and flagged |

`CELL_QC` takes a tiny `filtered_feature_bc_matrix` written by the fixture, not Cell Ranger:

| Case | Fixture | Asserts |
|---|---|---|
| scrnaseq | 10 cells, known per-cell values | the three RNA metrics, and the count passing each threshold |
| every cell fails | all below threshold | zero passing, and no crash on an empty result |
| scrnaseq leaves ATAC blank | no fragments | the ATAC columns are blank, not zero |

`FASTP`, `TEMPOSEQ_COUNT` and `MULTIQC_REPORT` get no metric tests: they are upstream tools and a
report writer, the stub runs cover their wiring, and testing them would be testing hisat2 and
MultiQC.

Two gaps are left open on purpose, both recorded here so they are chosen rather than forgotten:

- **`CELL_QC`'s multiome path.** Its fixture needs a bgzip-compressed fragments file and a tabix
  index, which no hand-written file can be. Generating one would make the fixture the output of a
  tool rather than something a reviewer can check by eye, so the ATAC metrics stay untested.
- **`PROBE_INDEX`'s manifest parsing.** It is the one script that reads an external vendor format,
  and a BioSpyder manifest parsed wrongly would give a silently wrong `probe2gene.tsv` and corrupt
  every gene count downstream. The hisat2 build around it is not worth testing; the parsing is, and
  it is the first thing to add after this phase lands.

#### Fixtures

Under `tests/data/`, separate from `assets/test/`, which stays what it is: placeholders for stub
runs. Every fixture is written by hand or by a script in `tests/data/`, is under a few kilobytes,
and is readable: a reviewer should be able to work out the expected metric from the input by hand.
No fixture is a subsample of real data, because then the expected values come from running the code
being tested.

#### CI

One `nf-test` job beside the existing `stub` matrix in `ci.yml`, running `nf-test test`. No shards,
no profile matrix, no `--changed-since`: at this size the whole suite is faster than deciding which
part of it to run. The stub matrix stays.

#### What is not built

- **An end-to-end run on real data.** Phase 6's launches are that, against inputs whose size is the
  point. A CI-sized copy would prove less and cost more.
- **Tests for the nf-core pipelines.** They are run unforked and test themselves.
- **A coverage target.** The list above is the coverage; a percentage over `main.nf` would mostly
  measure how much of it is `include` lines.

## Decisions

All made by the maintainer. None open.

- **Everything runs on Sage's Seqera Platform**, in the `complementaire-project` workspace, under `-profile sage`.
- **The repository moves to a Sage GitHub organization** and follows the conventions of `Sage-Bionetworks-Workflows` repositories: Apache-2.0 `LICENSE`, `.github/CODEOWNERS`, a pull request template, pre-commit hygiene hooks, and a CI workflow.
- **The four nf-core pipelines run unforked** (`rnaseq` 3.26.0, `atacseq` 2.1.2, `scrnaseq` 4.2.0, and `scdownstream` at its pinned commit), launched from Seqera's Launchpad or from an `orca-recipes` DAG-factory entry.
- **Multiome counting is `nf-core/scrnaseq --aligner cellrangerarc`**, so Seqera runs it like the other nf-core pipelines.
- **The scripts become one small Nextflow pipeline in this repository**, hand-written in the style of `nf-synapse`: `main.nf` chooses a workflow by `params.entry`, each step is a process under `modules/local/`, and `nextflow_schema.json` gives Seqera a launch form.
- **Data on Seqera is nf-core test profiles and full data converted from SRA.** Each nf-core pipeline is smoke-tested with `-profile test,sage`. Real inputs are the lab's public deposits, converted by nf-sra2fastq onto the workspace bucket and indexed into Synapse, on the full GRCh38 references in `s3://sage-igenomes` and the 10x `2020-A` references. The first real input is GSE195688's two human BMP ATAC replicates, SRR17818474 and SRR17818473, whose FASTQs are indexed into Synapse folder `syn78578643`.
- **TempO-Seq aligns with hisat2 and counts alignments at MAPQ 60 or above**, as EPA's `CompTox-httrpl` does (`hisat2 --no-spliced-alignment`, `aln_qual=60`).
- **CI is a stub run of each entry, an nf-test suite, and pre-commit checks.** The stub runs check the wiring; the nf-test suite checks the samplesheet validation in `main.nf` and the metrics the scripts in `bin/` compute. Phase 7 is the suite.
- **The evidence the repository is written from is held outside it**: the source memos, the Sage surveys and the annotated publications list.
- Unchanged: human data only; references are Sage's defaults (GRCh38, the 10x `2020-A` builds), not the lab's; bulk RNA-seq runs STAR+Salmon only; bulk ATAC takes two replicates so consensus peaks run; per-cell QC is one R script with one thresholds profile, writing a count table and no filtered object, with ATAC metrics from Signac; doublet annotation is optional; Cell Ranger runs as the lab ran it; TempO-Seq follows EPA's commands and thresholds and reports its QC flag without enforcing it.

### What follows from them

**Repository layout.**

```
nf-namhub-processing/
  main.nf, nextflow.config, nextflow_schema.json   this repository's pipeline
  modules/local/<process>/main.nf                  one process each
  bin/                                             cell_qc.R, build_probe_ref.sh, temposeq_count.sh, temposeq_qc.R
  conf/macs2_nolambda.config                       the MACS2 override for nf-core/atacseq
  conf/test.config                                 the stub-run test profile
  assets/test/                                     tiny placeholder inputs for stub runs
  nf-test.config, tests/                           the nf-test suite and its fixtures under tests/data/
  params/<pipeline>.yml                            Seqera params for each nf-core run and each entry here
  samplesheets/<pipeline>.csv                      samplesheets of bucket paths, nf-core formats unchanged
  samplesheets/sra2fastq_<accession>.csv           one per source accession, for the conversion runs
  orca-recipes/namhub_processing_configs.yaml      DAG-factory entries
  thresholds/, multiqc/                            as before
  plan.md, README.md, running.md
  LICENSE, .github/, .pre-commit-config.yaml, .gitignore
```


**The pipeline's interface.** Every entry takes `--entry`, `--input` (a CSV samplesheet) and `--outdir`.

| `entry` | Samplesheet columns | Other params (default) | Processes | Outputs under `outdir` |
|---|---|---|---|---|
| `cell_qc` | `sample,assay,matrix,fragments`: `assay` is `scrnaseq` or `multiome`; `matrix` a Cell Ranger `filtered_feature_bc_matrix` directory; `fragments` an `atac_fragments.tsv.gz`, empty for `scrnaseq` | `gtf` (required when any row has `fragments`), `cell_thresholds` (`${projectDir}/thresholds/jachim-2026.yml`) | `CELL_QC` | `cell_qc/<sample>_cell_qc_mqc.tsv` |
| `temposeq` | `sample,fastq_1`: single-end, one row per lane; rows sharing a `sample` are concatenated in row order | `probe_manifest` (GSE105050's manifest URL), `temposeq_thresholds` (`${projectDir}/thresholds/epa-httr.yml`), `read_len` (50), `mapq` (60) | `PROBE_INDEX` (manifest to probe fasta, `probe2gene.tsv` and hisat2 index), `FASTP`, `TEMPOSEQ_COUNT` (hisat2, samtools), `TEMPOSEQ_QC` | `temposeq/` (counts, gene counts, logs, `_mqc.tsv`), `reference/` |
| `report` | `name,path`: each `path` is a file or directory staged as is: a run's MultiQC data, a `_mqc.tsv`, or an ARC `summary.csv`, never a whole output directory | `multiqc_config` (`${projectDir}/multiqc/multiqc_config.yml`) | `MULTIQC_REPORT` | `multiqc/` |

Profiles: `docker`, `test` (stub fixtures from `assets/test/`), and `sage` and the other institutional profiles from nf-core/configs, included the way nf-core pipelines include them. Every process has a `stub:` block. Every container is a published biocontainer (or the mulled hisat2+samtools image nf-core's `hisat2/align` module uses) at a tag confirmed to exist on quay.io.

**How each run is launched.**

- Conversion: one nf-sra2fastq launch per source accession, before anything that reads its FASTQs. Each has a DAG-factory entry.
- The nf-core pipelines: Launchpad, or `tw launch`, with `params/<pipeline>.yml` and its samplesheet on the bucket. The test profile run first. The MACS2 override goes in as Nextflow config text.
- `temposeq`: launched like the nf-core runs, and it has a DAG-factory entry.
- `cell_qc` and `report` address earlier runs' outputs directly rather than through a samplesheet in Synapse, so they are launched by hand and have no DAG-factory entry.

## Out of scope, on purpose

- Comparisons against published numbers.
- Mouse data of any kind.
- New Airflow DAG code (the entries go into the existing DAG factory), Synapse webhooks or
  CurationTask triggers, and samplesheet generation from Synapse annotations.
- Pre-pipeline file checks (`py-dcqc`) and the GEO and ENA metadata cross-checks in
  `Sage-Bionetworks/namhub_qc_scripts`.
- IDR, which is not in `nf-core/atacseq`. The coverage table records the gap and this plan does not fill it.
- Mass spectrometry, Visium and spatial, long-read, WGS and WES. Spatial stays out until the
  centers say which platform they are on: sequencing-based and imaging-based spatial need different
  pipelines, and the imaging one needs a cell-segmentation step no other assay here has.
- Concentration-response modeling and points of departure, which is where TAMU's own TempO-Seq
  workflow continues past the counts phase 6 produces.
- EPA's `CompTox-httrpl` as a system, and `temposeqcount`; phase 6 says why.
- Any new data type, format or standard. Samplesheets and outputs are nf-core's or 10x's, unchanged.
- A report format other than MultiQC.
- Differential expression, clustering, WNN, or any analysis past QC. `nf-core/differentialabundance`
  2.0.0 is the next hop and is named here so nobody builds one.
