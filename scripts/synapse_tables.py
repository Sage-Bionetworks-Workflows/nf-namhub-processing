# /// script
# requires-python = ">=3.11"
# dependencies = ["synapseclient[pandas]>=4.9"]
# ///
"""Records this project's Seqera runs and their QC metrics in two Synapse tables.

    uv run scripts/synapse_tables.py launched --run-id ID --name RUN --pipeline URL --revision REV
                                              --outdir S3_URI --samplesheet CSV
    uv run scripts/synapse_tables.py ended --run-id ID
    uv run scripts/synapse_tables.py sync [--wait]
    uv run scripts/synapse_tables.py refresh
    uv run scripts/synapse_tables.py wiki

Both tables live in the project PROJECT and are created on first use.

`runs` has one row per Seqera run: what ran, on which dataset and samples, its status, when Seqera
received and finished it, and where its outputs are. `launched` adds the row; `ended` sets the final
status and completion time from Seqera and, for a run that succeeded, loads its metrics.

`metrics` is long: one row per sample, metric and run, read from what the run published.
  - nf-core runs: the general statistics in MultiQC's multiqc_data.json, with the MultiQC section
    each came from as the source (e.g. "MERGED LIB: Picard (filtered)").
  - nf-sra2fastq: manifest/fastq.csv, the read length and size of each FASTQ.
  - temposeq and cell_qc: their *_mqc.tsv tables.
Metrics with no value are left out. A run's metrics are replaced whenever they are loaded, so `ended`
can be run again.

`sync` brings every run in the table that has not ended up to date with Seqera: its current status,
and for a run that has ended, what `ended` records. With --wait it repeats every ten minutes until
every run in the table has ended. `refresh` does the same for every run in the table, ended or not,
so a change to how metrics are read reaches runs already recorded.

`wiki` writes the project's Results wiki page: live queries of both tables, one section per assay.

Reads runs from the Seqera API and the bucket through Seqera Data Explorer with tw, so it needs the
same TOWER_* environment as scripts/launch.sh, and Synapse credentials in ~/.synapseConfig or
SYNAPSE_AUTH_TOKEN.
"""

import argparse
import csv
import datetime as dt
import json
import math
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path
from urllib.parse import quote

import pandas as pd
import synapseclient
from synapseclient import Column, Schema, Table, Wiki

PROJECT = "syn78863078"
BUCKET = "complementaire-project-tower-bucket"
REPOSITORY = "https://github.com/Sage-Bionetworks-Workflows/nf-namhub-processing"
SEQERA_WATCH = "https://tower.sagebionetworks.org/orgs/Sage-Bionetworks/workspaces/complementaire-project/watch/"

DATASETS = {
    "atacseq": "GSE195688",
    "rnaseq": "GSE195688",
    "scrnaseq": "GSE267139",
    "scdownstream": "GSE267139",
    "scrnaseq_arc": "GSE260926",
    "temposeq": "GSE268877",
    "cell_qc": "GSE267139, GSE260926",
    "report": "all",
}

# Where each run publishes the metrics, relative to its outdir.
MULTIQC_JSON = {
    "atacseq": "multiqc/narrow_peak/multiqc_data/multiqc_data.json",
    "rnaseq": "multiqc/star_salmon/multiqc_report_data/multiqc_data.json",
    "scrnaseq": "multiqc/multiqc_data/multiqc_data.json",
    "scrnaseq_arc": "multiqc/multiqc_data/multiqc_data.json",
}
MQC_TSV_DIR = {"temposeq": "temposeq", "cell_qc": "cell_qc"}

RUNS_COLUMNS = [
    Column(name="seqera_run", columnType="STRING", maximumSize=20),
    Column(name="run_name", columnType="STRING", maximumSize=50),
    Column(name="dataset", columnType="STRING", maximumSize=50),
    Column(name="samples", columnType="STRING", maximumSize=1000),
    Column(name="pipeline", columnType="STRING", maximumSize=150),
    Column(name="revision", columnType="STRING", maximumSize=60),
    Column(name="status", columnType="STRING", maximumSize=20),
    Column(name="launched", columnType="DATE"),
    Column(name="ended", columnType="DATE"),
    Column(name="outdir", columnType="STRING", maximumSize=250),
    Column(name="seqera_url", columnType="LINK", maximumSize=200),
]
METRICS_COLUMNS = [
    Column(name="seqera_run", columnType="STRING", maximumSize=20),
    Column(name="run_name", columnType="STRING", maximumSize=50),
    Column(name="dataset", columnType="STRING", maximumSize=50),
    Column(name="sample", columnType="STRING", maximumSize=150),
    Column(name="source", columnType="STRING", maximumSize=100),
    Column(name="metric", columnType="STRING", maximumSize=150),
    Column(name="value", columnType="DOUBLE"),
    Column(name="text_value", columnType="STRING", maximumSize=100),
    Column(name="run_date", columnType="DATE"),
    Column(name="threshold", columnType="DOUBLE"),
    Column(name="passes", columnType="BOOLEAN"),
    Column(name="lab_value", columnType="DOUBLE"),
]


def tw(*args: str) -> str:
    return subprocess.run(["tw", *args], check=True, capture_output=True, text=True).stdout


def workspace_credentials() -> str:
    for line in tw("credentials", "list").splitlines():
        cells = [c.strip() for c in line.split("|")]
        if len(cells) >= 3 and cells[1] == "aws" and cells[2] == "complementaire-project":
            return cells[0]
    sys.exit("synapse_tables.py: no AWS credentials named complementaire-project in the workspace")


def bucket_key(s3_uri: str) -> str:
    prefix = f"s3://{BUCKET}/"
    if not s3_uri.startswith(prefix):
        sys.exit(f"synapse_tables.py: {s3_uri} is not on {BUCKET}")
    return s3_uri[len(prefix):].strip("/")


def download(key: str, dest: Path, cred: str) -> Path | None:
    """Downloads one object from the bucket into dest; returns its local path, or None if absent."""
    try:
        tw("data-links", "download", "--name", BUCKET, "-c", cred, "-o", str(dest), key)
    except subprocess.CalledProcessError:
        return None
    path = dest / Path(key).name
    return path if path.exists() else None


def list_names(key: str, cred: str) -> list[str]:
    out = tw("data-links", "browse", "--name", BUCKET, "-c", cred, "--path", key)
    names = []
    for line in out.splitlines():
        cells = [c.strip() for c in line.split("|")]
        if len(cells) >= 3 and cells[0] in ("FILE", "FOLDER"):
            names.append(cells[1].rstrip("/"))
    return names


def ensure_table(syn: synapseclient.Synapse, name: str, columns: list[Column]) -> str:
    table_id = syn.findEntityId(name, parent=PROJECT)
    if table_id:
        return table_id
    return syn.store(Schema(name=name, columns=columns, parent=PROJECT)).id


def query(syn: synapseclient.Synapse, sql: str) -> pd.DataFrame:
    return syn.tableQuery(sql).asDataFrame()


def samples_in(samplesheet: Path) -> str:
    """The samplesheet's samples in order. With a replicate column (nf-core/atacseq), each replicate
    is listed under the name the pipeline gives it, <sample>_REP<replicate>."""
    with samplesheet.open(newline="") as f:
        reader = csv.DictReader(f)
        first = reader.fieldnames[0]
        names = [
            f"{row[first]}_REP{row['replicate']}" if row.get("replicate") else row[first]
            for row in reader
            if row.get(first)
        ]
    return ", ".join(dict.fromkeys(names))


def dataset_for(run_name: str) -> str:
    if run_name.startswith("sra2fastq_"):
        return run_name.removeprefix("sra2fastq_").upper()
    return DATASETS.get(run_name, "")


def number(text: str) -> float | None:
    try:
        return float(text)
    except (TypeError, ValueError):
        return None


def multiqc_rows(path: Path) -> list[tuple[str, str, str, object]]:
    """(source, sample, metric, value) from MultiQC's general statistics, in either JSON layout:
    a list of {sample: {metric: value}} with a parallel list of headers (MultiQC 1.13 and earlier),
    or {module: {sample: {metric: value}}} with headers keyed the same way (later versions).

    The source is the section's namespace, which tells apart blocks that share sample and metric
    names, such as nf-core/atacseq's filtered and unfiltered SAMtools stats. Headers cover only the
    columns MultiQC displays, so the namespace is taken from any header in the block."""
    data = json.loads(path.read_text())
    stats = data.get("report_general_stats_data") or []
    headers = data.get("report_general_stats_headers") or []
    if isinstance(stats, list):
        blocks = [(block, header, "") for block, header in zip(stats, headers)]
    else:
        blocks = [(block, headers.get(module) or {}, module) for module, block in stats.items()]
    rows = []
    for block, header, fallback in blocks:
        source = next((h["namespace"] for h in header.values() if h.get("namespace")), fallback)
        for sample, metrics in block.items():
            for metric, value in metrics.items():
                rows.append((source, sample, metric, value))
    return rows


def mqc_tsv_rows(path: Path, source: str) -> list[tuple[str, str, str, object]]:
    """(source, sample, metric, value) from a MultiQC custom-content table: '#' header lines, then a
    tab-separated table whose first column is the sample."""
    lines = [line for line in path.read_text().splitlines() if line and not line.startswith("#")]
    reader = csv.reader(lines, delimiter="\t")
    header = next(reader)
    rows = []
    for row in reader:
        for metric, value in zip(header[1:], row[1:]):
            rows.append((source, row[0], metric, value))
    return rows


def manifest_rows(path: Path) -> list[tuple[str, str, str, object]]:
    rows = []
    with path.open(newline="") as f:
        for rec in csv.DictReader(f):
            read = f"read{rec['Read']}" if rec["Read"] else "read"
            rows.append(("nf-sra2fastq manifest", rec["Run"], f"{read}_mean_length", rec["ReadLength"]))
            rows.append(("nf-sra2fastq manifest", rec["Run"], f"{read}_size_bytes", rec["Size"]))
    return rows


def collect_metrics(run_name: str, outdir: str, cred: str) -> list[tuple[str, str, str, object]]:
    base = bucket_key(outdir)
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        if run_name.startswith("sra2fastq_"):
            path = download(f"{base}/manifest/fastq.csv", tmp, cred)
            return manifest_rows(path) if path else []
        if run_name in MULTIQC_JSON:
            path = download(f"{base}/{MULTIQC_JSON[run_name]}", tmp, cred)
            return multiqc_rows(path) if path else []
        if run_name in MQC_TSV_DIR:
            folder = f"{base}/{MQC_TSV_DIR[run_name]}"
            rows = []
            for name in list_names(folder, cred):
                if name.endswith("_mqc.tsv"):
                    path = download(f"{folder}/{name}", tmp, cred)
                    if path:
                        rows += mqc_tsv_rows(path, run_name)
            return rows
    return []


ENDED = {"SUCCEEDED", "FAILED", "CANCELLED", "UNKNOWN"}


def seqera_workflow(run_id: str) -> dict:
    """The run as the Seqera API reports it: status, and submit and complete times."""
    url = (
        f"{os.environ['TOWER_API_ENDPOINT'].rstrip('/')}/workflow/{run_id}"
        f"?workspaceId={os.environ['TOWER_WORKSPACE_ID']}"
    )
    request = urllib.request.Request(
        url, headers={"Authorization": f"Bearer {os.environ['TOWER_ACCESS_TOKEN']}"}
    )
    with urllib.request.urlopen(request) as response:
        return json.load(response)["workflow"]


def utc_time(iso: str | None) -> pd.Timestamp:
    """A Seqera time as a naive UTC timestamp, which synapseclient stores as that instant; Synapse
    shows it in the viewer's time zone."""
    return pd.Timestamp(iso).tz_convert(None) if iso else pd.NaT


def launched(syn: synapseclient.Synapse, args: argparse.Namespace) -> None:
    runs_id = ensure_table(syn, "runs", RUNS_COLUMNS)
    if not query(syn, f"SELECT seqera_run FROM {runs_id} WHERE seqera_run = '{args.run_id}'").empty:
        print(f"run {args.run_id} is already in the runs table")
        return
    workflow = seqera_workflow(args.run_id)
    row = {
        "seqera_run": args.run_id,
        "run_name": args.name,
        "dataset": dataset_for(args.name),
        "samples": samples_in(Path(args.samplesheet)),
        "pipeline": args.pipeline,
        "revision": args.revision,
        "status": workflow["status"],
        "launched": utc_time(workflow.get("submit")),
        "ended": pd.NaT,
        "outdir": args.outdir,
        "seqera_url": SEQERA_WATCH + args.run_id,
    }
    syn.store(Table(runs_id, pd.DataFrame([row])))
    print(f"recorded run {args.run_id} ({args.name}) in the runs table")


def update_run(syn: synapseclient.Synapse, runs_id: str, workflow: dict) -> pd.Series:
    """Sets a run's status and times from Seqera; returns the run's row."""
    run_id = workflow["id"]
    result = syn.tableQuery(f"SELECT * FROM {runs_id} WHERE seqera_run = '{run_id}'")
    runs = result.asDataFrame()
    if runs.empty:
        sys.exit(f"synapse_tables.py: run {run_id} is not in the runs table; record its launch first")
    runs["status"] = workflow["status"]
    runs["launched"] = utc_time(workflow.get("submit"))
    runs["ended"] = utc_time(workflow.get("complete")) if workflow["status"] in ENDED else pd.NaT
    syn.store(Table(runs_id, runs, etag=result.etag))
    return runs.iloc[0]


def record_end(syn: synapseclient.Synapse, workflow: dict) -> None:
    run_id, status = workflow["id"], workflow["status"]
    runs_id = ensure_table(syn, "runs", RUNS_COLUMNS)
    metrics_id = ensure_table(syn, "metrics", METRICS_COLUMNS)
    run = update_run(syn, runs_id, workflow)
    print(f"run {run_id}: {status}")
    if status != "SUCCEEDED":
        return

    rows = collect_metrics(run["run_name"], run["outdir"], workspace_credentials())
    if not rows:
        print(f"run {run_id}: no metrics found under {run['outdir']}; its recorded metrics are kept")
        return
    old = syn.tableQuery(f"SELECT * FROM {metrics_id} WHERE seqera_run = '{run_id}'")
    if len(old.asRowSet().rows):
        syn.delete(old.asRowSet())
    records = []
    for source, sample, metric, value in rows:
        num = number(value)
        if value is None or (num is not None and math.isnan(num)):
            continue
        records.append({
            "seqera_run": run_id,
            "run_name": run["run_name"],
            "dataset": run["dataset"],
            "sample": str(sample),
            "source": str(source)[:100],
            "metric": str(metric)[:150],
            "value": num,
            "text_value": None if num is not None else str(value)[:100],
            "run_date": run["launched"],
            "threshold": None,
            "passes": None,
            "lab_value": None,
        })
    if records:
        syn.store(Table(metrics_id, pd.DataFrame(records)))
    print(f"run {run_id}: {len(records)} metrics loaded")


def ended(syn: synapseclient.Synapse, args: argparse.Namespace) -> None:
    record_end(syn, seqera_workflow(args.run_id))


def bring_up_to_date(syn: synapseclient.Synapse, runs_id: str, runs: pd.DataFrame) -> int:
    """Records each run's current state from Seqera; returns how many have not ended."""
    still_open = 0
    for run_id, recorded in zip(runs["seqera_run"], runs["status"]):
        workflow = seqera_workflow(run_id)
        if workflow["status"] in ENDED:
            record_end(syn, workflow)
        else:
            still_open += 1
            update_run(syn, runs_id, workflow)
            if workflow["status"] != recorded:
                print(f"run {run_id}: {workflow['status']}")
    return still_open


def sync(syn: synapseclient.Synapse, args: argparse.Namespace) -> None:
    runs_id = ensure_table(syn, "runs", RUNS_COLUMNS)
    while True:
        open_runs = query(syn, f"SELECT seqera_run, status FROM {runs_id} WHERE ended IS NULL")
        still_open = bring_up_to_date(syn, runs_id, open_runs)
        print(f"{dt.datetime.now():%Y-%m-%d %H:%M} sync: {still_open} runs not ended", flush=True)
        if not args.wait or still_open == 0:
            return
        time.sleep(600)


def refresh(syn: synapseclient.Synapse, args: argparse.Namespace) -> None:
    runs_id = ensure_table(syn, "runs", RUNS_COLUMNS)
    still_open = bring_up_to_date(syn, runs_id, query(syn, f"SELECT seqera_run, status FROM {runs_id}"))
    print(f"refresh: {still_open} runs not ended")


ASSAY_SECTIONS = [
    ("Bulk ATAC-seq: GSE195688, nf-core/atacseq", "atacseq"),
    ("Bulk RNA-seq: GSE195688, nf-core/rnaseq", "rnaseq"),
    ("scRNA-seq: GSE267139, nf-core/scrnaseq with Cell Ranger", "scrnaseq"),
    ("10x Multiome: GSE260926, nf-core/scrnaseq with Cell Ranger ARC", "scrnaseq_arc"),
    ("TempO-Seq: GSE268877, nf-namhub-processing temposeq", "temposeq"),
    ("Per-cell QC against the lab's thresholds: nf-namhub-processing cell_qc", "cell_qc"),
]


def results_page(runs_id: str, metrics_id: str) -> tuple[str, list[str]]:
    """The Results page's markdown, and the queries it embeds."""
    queries = []

    def table(sql: str) -> str:
        queries.append(sql)
        # Spaces stay literal: the web client finds the table ID with /from\s+syn\d+/ before decoding.
        encoded = "".join(c if c.isalnum() or c == " " else quote(c, safe="") for c in sql)
        if not re.search(r"from\s+syn\d+", encoded, re.IGNORECASE):
            sys.exit(f"synapse_tables.py: the web client would find no table in: {encoded}")
        return "${synapsetable?query=" + encoded + "&showquery=false&tableonly=true}"

    md = f"""Public GEO deposits from two Complement-ARIE Technology Development Centers, run through existing pipelines on Sage's Seqera Platform (workspace `complementaire-project`, `-profile sage`). Each dataset's SRA runs are converted to FASTQ with nf-sra2fastq, then processed by the pipeline for its assay.

Everything below is a live query of two tables in this project: [runs](#!Synapse:{runs_id}), one row per Seqera run, and [metrics](#!Synapse:{metrics_id}), one row per run, sample and QC metric. Both are written by `scripts/launch.sh` in [nf-namhub-processing]({REPOSITORY}) as runs launch and finish.

### Runs

{table(f"SELECT run_name, dataset, samples, pipeline, revision, status, launched, ended, seqera_url FROM {runs_id} ORDER BY launched DESC, run_name")}

### Conversions

Read length and size of every FASTQ nf-sra2fastq published.

{table(f"SELECT dataset, sample, metric, value FROM {metrics_id} WHERE run_name LIKE 'sra2fastq_%' ORDER BY dataset, sample, metric")}
"""
    for title, run in ASSAY_SECTIONS:
        md += f"""
### {title}

{table(f"SELECT sample, source, metric, value, text_value, run_date FROM {metrics_id} WHERE run_name = '{run}' ORDER BY sample, source, metric")}
"""
    md += f"""
### Each run's metrics across its samples

Mean, minimum and maximum of every numeric metric over the samples that report it.

{table(f"SELECT run_name, source, metric, COUNT(value) AS n_samples, AVG(value) AS mean_value, MIN(value) AS min_value, MAX(value) AS max_value FROM {metrics_id} WHERE value IS NOT NULL GROUP BY run_name, source, metric ORDER BY run_name, source, metric")}
"""
    return md, queries


def wiki(syn: synapseclient.Synapse, args: argparse.Namespace) -> None:
    runs_id = ensure_table(syn, "runs", RUNS_COLUMNS)
    metrics_id = ensure_table(syn, "metrics", METRICS_COLUMNS)
    md, queries = results_page(runs_id, metrics_id)
    for sql in queries:
        syn.tableQuery(sql)
    project = syn.get(PROJECT)
    home = next((h for h in syn.getWikiHeaders(project) if "parentId" not in h), None)
    if home is None:
        home = syn.store(Wiki(owner=project, title="NAMHub processing test", markdown=""))
        home_id = home.id
    else:
        home_id = home["id"]
    page = next((h for h in syn.getWikiHeaders(project) if h.get("title") == "Results"), None)
    if page is None:
        results = syn.store(Wiki(owner=project, title="Results", markdown=md, parentWikiId=home_id))
    else:
        results = syn.getWiki(project, subpageId=page["id"])
        results.markdown = md
        results = syn.store(results)
    print(f"https://www.synapse.org/Synapse:{PROJECT}/wiki/{results.id}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("launched")
    for opt in ("--run-id", "--name", "--pipeline", "--revision", "--outdir", "--samplesheet"):
        p.add_argument(opt, required=True)
    p = sub.add_parser("ended")
    p.add_argument("--run-id", required=True)
    p = sub.add_parser("sync")
    p.add_argument("--wait", action="store_true", help="repeat every ten minutes until every run has ended")
    sub.add_parser("refresh")
    sub.add_parser("wiki")
    args = parser.parse_args()

    syn = synapseclient.Synapse(silent=True)
    syn.login(silent=True)
    commands = {"launched": launched, "ended": ended, "sync": sync, "refresh": refresh, "wiki": wiki}
    commands[args.command](syn, args)


if __name__ == "__main__":
    main()
