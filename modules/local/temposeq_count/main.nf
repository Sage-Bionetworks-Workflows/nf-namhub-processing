// Align one sample's trimmed reads to the probe index and count reads per probe.
process TEMPOSEQ_COUNT {
    tag "${meta.id}"
    label 'process_low'
    container 'quay.io/biocontainers/mulled-v2-a97e90b3b802d1da3d6958e0867610c718cb5eb1:2cdf6bf1e92acbeb9b2834b1c58754167173a410-0'
    publishDir "${params.outdir}/temposeq", mode: 'copy'

    input:
    tuple val(meta), path(reads)
    path index

    output:
    tuple val(meta), path("${meta.id}.probe_counts.tsv"), emit: counts
    tuple val(meta), path("${meta.id}.hisat2.summary.txt"), emit: summary

    script:
    """
    temposeq_count.sh \\
        --sample ${meta.id} \\
        --fastq ${reads} \\
        --index ${index}/probes \\
        --mapq ${params.mapq} \\
        --threads ${task.cpus} \\
        --outdir .
    """

    stub:
    """
    touch ${meta.id}.probe_counts.tsv ${meta.id}.hisat2.summary.txt
    """
}
