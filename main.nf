// QC steps no nf-core pipeline provides. --entry chooses one:
//
//   cell_qc   count cells in Cell Ranger filtered matrices against a lab's per-cell thresholds
//   temposeq  TempO-Seq reads to per-probe and per-gene counts, with EPA's per-sample QC flag
//   report    one MultiQC report over earlier runs' MultiQC data and custom-content tables
//
// Each entry reads the CSV samplesheet at --input and writes under --outdir. A relative path in a
// samplesheet is resolved against the samplesheet's own directory.

include { CELL_QC        } from './modules/local/cell_qc'
include { PROBE_INDEX    } from './modules/local/probe_index'
include { FASTP          } from './modules/local/fastp'
include { TEMPOSEQ_COUNT } from './modules/local/temposeq_count'
include { TEMPOSEQ_QC    } from './modules/local/temposeq_qc'
include { MULTIQC_REPORT } from './modules/local/multiqc_report'

// The samplesheet's rows as maps, after checking it has the columns the entry needs.
def readSamplesheet(List columns) {
    if (!params.input) {
        error "--input is required: a CSV samplesheet with columns ${columns.join(',')}"
    }
    def rows = file(params.input, checkIfExists: true).splitCsv(header: true, strip: true)
    if (!rows) {
        error "${params.input} has no rows"
    }
    def missing = columns.findAll { column -> !(column in rows[0].keySet()) }
    if (missing) {
        error "${params.input} lacks column(s): ${missing.join(', ')}"
    }
    return rows
}

// A samplesheet value as a path that exists.
def samplesheetPath(String value, String what) {
    def absolute = value.startsWith('/') || value ==~ /^[A-Za-z][A-Za-z0-9+.-]*:\/\/.+/
    def path = absolute ? file(value) : file(params.input).parent.resolve(value)
    if (!path.exists()) {
        error "${params.input}: ${what} ${value} does not exist"
    }
    return path
}

// Names become file names, so they are kept to a safe alphabet and must be unique where required.
def checkNames(List rows, String column, boolean unique) {
    rows.each { row ->
        if (!(row[column] ==~ /[A-Za-z0-9._-]+/)) {
            error "${params.input}: ${column} '${row[column]}' may contain only letters, digits, '.', '_' and '-'"
        }
    }
    def repeated = rows.countBy { row -> row[column] }.findAll { _name, count -> count > 1 }.keySet()
    if (unique && repeated) {
        error "${params.input}: ${column} repeated: ${repeated.join(', ')}"
    }
}

// One entry per row: [meta, matrix, fragments, index]. A scRNA-seq row has no fragments, so its
// fragments and index are empty.
def cellQcSamples(List rows) {
    return rows.collect { row ->
        if (!(row.assay in ['scrnaseq', 'multiome'])) {
            error "${params.input}: sample ${row.sample} has assay '${row.assay}'; use scrnaseq or multiome"
        }
        if (row.assay == 'multiome' && !row.fragments) {
            error "${params.input}: multiome sample ${row.sample} needs fragments"
        }
        if (row.assay == 'scrnaseq' && row.fragments) {
            error "${params.input}: scrnaseq sample ${row.sample} takes no fragments"
        }
        def matrix = samplesheetPath(row.matrix, "matrix for ${row.sample}")
        // Signac reads fragments through their tabix index, which Cell Ranger ARC writes alongside.
        def fragments = row.fragments ? samplesheetPath(row.fragments, "fragments for ${row.sample}") : []
        def index = row.fragments ? samplesheetPath("${row.fragments}.tbi", "fragments index for ${row.sample}") : []
        [[id: row.sample, assay: row.assay], matrix, fragments, index]
    }
}

// The GTF that places transcription start sites. Only a sample with fragments needs one, so a
// samplesheet of scRNA-seq rows runs without --gtf.
def cellQcGtf(List samples) {
    def needsGtf = samples.any { sample -> sample[2] }
    if (needsGtf && !params.gtf) {
        error "--gtf is required when a row has fragments: it places the transcription start sites"
    }
    return needsGtf ? file(params.gtf, checkIfExists: true) : []
}

// One entry per sample: [meta, fastqs]. Rows sharing a sample are its lanes, kept in row order,
// because that is the order FASTP concatenates them in.
def temposeqLanes(List rows) {
    def lanes = [:]
    rows.each { row ->
        if (!(row.fastq_1 ==~ /.+\.f(ast)?q\.gz/)) {
            error "${params.input}: ${row.fastq_1} is not a .fastq.gz or .fq.gz file"
        }
        lanes.get(row.sample, []) << samplesheetPath(row.fastq_1, "fastq_1 for ${row.sample}")
    }
    return lanes.collect { sample, fastqs -> [[id: sample], fastqs] }
}

// Each row's path, staged as it is given.
def reportPaths(List rows) {
    return rows.collect { row ->
        def path = samplesheetPath(row.path, "path for ${row.name}")
        // MultiQC reads an earlier report only through multiqc.parquet, which it writes from 1.29 on.
        if (path.isDirectory() && !path.resolve('multiqc.parquet').exists()) {
            log.warn "${row.name}: ${row.path} has no multiqc.parquet; MultiQC data from before 1.29 adds nothing to the report"
        }
        path
    }
}

workflow CELL_QC_ENTRY {
    main:
    def rows = readSamplesheet(['sample', 'assay', 'matrix', 'fragments'])
    checkNames(rows, 'sample', true)

    def samples = cellQcSamples(rows)
    CELL_QC(channel.fromList(samples), cellQcGtf(samples), file(params.cell_thresholds, checkIfExists: true))
}

workflow TEMPOSEQ_ENTRY {
    main:
    def rows = readSamplesheet(['sample', 'fastq_1'])
    checkNames(rows, 'sample', false)

    def ch_reads = channel.fromList(temposeqLanes(rows))

    PROBE_INDEX(file(params.probe_manifest, checkIfExists: true))
    FASTP(ch_reads)
    TEMPOSEQ_COUNT(FASTP.out.reads, PROBE_INDEX.out.index)
    TEMPOSEQ_QC(
        TEMPOSEQ_COUNT.out.counts.join(TEMPOSEQ_COUNT.out.summary),
        PROBE_INDEX.out.probe2gene,
        file(params.temposeq_thresholds, checkIfExists: true)
    )
}

workflow REPORT_ENTRY {
    main:
    def rows = readSamplesheet(['name', 'path'])
    checkNames(rows, 'name', true)

    MULTIQC_REPORT(rows.collect { row -> row.name }, reportPaths(rows), file(params.multiqc_config, checkIfExists: true))
}

workflow {
    def entries = ['cell_qc', 'temposeq', 'report']
    if (!params.entry) {
        error "--entry is required. Select one of: ${entries.join(', ')}"
    }
    if (!(params.entry in entries)) {
        error "Invalid entry '${params.entry}'. Select one of: ${entries.join(', ')}"
    }
    if (!params.outdir) {
        error "--outdir is required"
    }

    if (params.entry == 'cell_qc') {
        CELL_QC_ENTRY()
    }
    else if (params.entry == 'temposeq') {
        TEMPOSEQ_ENTRY()
    }
    else {
        REPORT_ENTRY()
    }
}
