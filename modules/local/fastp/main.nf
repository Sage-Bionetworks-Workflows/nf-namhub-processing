// Join a sample's lanes and cut reads to the probe length, with adapter trimming off.
//
// The probe construct is the read, so an adapter pass corrupts it; this is why nf-core/rnaseq is not
// reused for TempO-Seq. EPA's CompTox-httrpl trims inside hisat2 (--trim3); TAMU runs fastp first,
// as here, which is the same cut one step earlier. Quality filtering is off so the QC downstream
// sees every read sequenced.
process FASTP {
    tag "${meta.id}"
    label 'process_low'
    container 'quay.io/biocontainers/fastp:1.4.0--h43da1c4_0'
    publishDir "${params.outdir}/temposeq", mode: 'copy', pattern: '*.fastp.{json,log}'

    input:
    tuple val(meta), path(reads, stageAs: 'lane??/*')

    output:
    tuple val(meta), path("${meta.id}.trimmed.fastq.gz"), emit: reads
    tuple val(meta), path("${meta.id}.fastp.json"), emit: json
    tuple val(meta), path("${meta.id}.fastp.log"), emit: log

    script:
    def prefix = meta.id
    """
    # gzip members concatenate, so this is a valid .gz. It is named for the sample because fastp
    # records its input file name and MultiQC takes the sample name from that.
    cat ${reads} > ${prefix}.fastq.gz

    fastp \\
        --in1 ${prefix}.fastq.gz \\
        --out1 ${prefix}.trimmed.fastq.gz \\
        --max_len1 ${params.read_len} \\
        --disable_adapter_trimming \\
        --disable_quality_filtering \\
        --thread ${task.cpus} \\
        --json ${prefix}.fastp.json \\
        --html /dev/null \\
        2> ${prefix}.fastp.log
    """

    stub:
    def prefix = meta.id
    """
    touch ${prefix}.trimmed.fastq.gz ${prefix}.fastp.json ${prefix}.fastp.log
    """
}
