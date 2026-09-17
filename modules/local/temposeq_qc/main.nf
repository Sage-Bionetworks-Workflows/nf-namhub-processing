// EPA's per-sample metrics and QC flag, and probe counts summed to genes; bin/temposeq_qc.R does
// the work in base R.
process TEMPOSEQ_QC {
    tag "${meta.id}"
    label 'process_single'
    container 'quay.io/biocontainers/r-base:4.4.1'
    publishDir "${params.outdir}/temposeq", mode: 'copy'

    input:
    tuple val(meta), path(counts), path(summary)
    path probe2gene
    path thresholds

    output:
    tuple val(meta), path("${meta.id}_temposeq_qc_mqc.tsv"), emit: table
    tuple val(meta), path("${meta.id}.gene_counts.tsv"), emit: gene_counts

    script:
    """
    temposeq_qc.R \\
        --sample ${meta.id} \\
        --counts ${counts} \\
        --hisat2-summary ${summary} \\
        --probe2gene ${probe2gene} \\
        --thresholds ${thresholds} \\
        --outdir .
    """

    stub:
    """
    touch ${meta.id}_temposeq_qc_mqc.tsv ${meta.id}.gene_counts.tsv
    """
}
