// Count one sample's cells against the per-cell thresholds; bin/cell_qc.R does the work.
process CELL_QC {
    tag "${meta.id}"
    label 'process_medium'
    container 'quay.io/biocontainers/r-signac:1.17.1--r45h119cb76_1'
    publishDir "${params.outdir}/cell_qc", mode: 'copy'

    input:
    tuple val(meta), path(matrix), path(fragments), path(fragments_index)
    path gtf
    path thresholds

    output:
    tuple val(meta), path("${meta.id}_cell_qc_mqc.tsv"), emit: table

    script:
    def atac = fragments ? "--fragments ${fragments} --gtf ${gtf}" : ''
    """
    cell_qc.R \\
        --sample ${meta.id} \\
        --assay ${meta.assay} \\
        --matrix ${matrix} \\
        --thresholds ${thresholds} \\
        --outdir . \\
        ${atac}
    """

    stub:
    """
    touch ${meta.id}_cell_qc_mqc.tsv
    """
}
