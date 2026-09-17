// One MultiQC report over files from earlier runs: their MultiQC data, _mqc.tsv tables, and
// Cell Ranger ARC summary.csv files, which multiqc/multiqc_config.yml reads as custom content.
//
// Each input is linked under its samplesheet name. MultiQC skips every directory called
// multiqc_data, even one named on the command line, so an earlier run's data is passed as the
// multiqc.parquet inside it, which MultiQC 1.29 and later write and this version loads.
process MULTIQC_REPORT {
    label 'process_single'
    container 'quay.io/biocontainers/multiqc:1.35--pyhdfd78af_2'
    publishDir "${params.outdir}/multiqc", mode: 'copy'

    input:
    val names
    path inputs, stageAs: 'input??/*'
    path config

    output:
    path 'multiqc_report.html', emit: report
    path 'multiqc_data', emit: data

    script:
    """
    names=(${names.join(' ')})
    staged=(${inputs})
    targets=()
    for i in "\${!staged[@]}"; do
        mkdir -p "named/\${names[\$i]}"
        link="named/\${names[\$i]}/\$(basename "\${staged[\$i]}")"
        ln -s "\$PWD/\${staged[\$i]}" "\$link"
        if [[ -d "\$link" && -e "\$link/multiqc.parquet" ]]; then
            targets+=("\$link/multiqc.parquet")
        else
            targets+=("\$link")
        fi
    done

    # The config sets a title, which MultiQC would otherwise put into both output names.
    multiqc \\
        --config ${config} \\
        --filename multiqc_report.html \\
        --cl-config 'data_dir_name: multiqc_data' \\
        --outdir . \\
        "\${targets[@]}"
    """

    stub:
    """
    mkdir multiqc_data
    touch multiqc_report.html multiqc_data/multiqc.parquet
    """
}
