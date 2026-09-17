// Turn a BioSpyder probe manifest into a probe fasta, a probe-to-gene map and a hisat2 index.
// Same image as TEMPOSEQ_COUNT, so the index is built and read by one hisat2 version.
process PROBE_INDEX {
    tag "${manifest.name}"
    label 'process_single'
    container 'quay.io/biocontainers/mulled-v2-a97e90b3b802d1da3d6958e0867610c718cb5eb1:2cdf6bf1e92acbeb9b2834b1c58754167173a410-0'
    publishDir "${params.outdir}/reference", mode: 'copy'

    input:
    path manifest

    output:
    path 'probes.fa', emit: fasta
    path 'probe2gene.tsv', emit: probe2gene
    path 'hisat2', emit: index

    script:
    """
    build_probe_ref.sh \\
        --manifest ${manifest} \\
        --outdir . \\
        --threads ${task.cpus}
    """

    stub:
    """
    touch probes.fa probe2gene.tsv
    mkdir hisat2
    touch hisat2/probes.1.ht2
    """
}
