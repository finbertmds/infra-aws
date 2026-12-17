"""Generate the editable draw.io diagrams (docs/diagrams/*.drawio).

The .drawio files are plain (uncompressed) mxGraph XML: open them with draw.io / diagrams.net
or the VS Code Draw.io extension and edit freely. Re-running this script overwrites them.

    python docs/diagrams/build_drawio.py
"""
from __future__ import annotations

from pathlib import Path
from xml.sax.saxutils import escape

OUT = Path(__file__).resolve().parent

STYLE = {
    "aws": "rounded=1;whiteSpace=wrap;html=1;fillColor=#FFF2CC;strokeColor=#D6B656;",
    "store": "shape=cylinder3;whiteSpace=wrap;html=1;boundedLbl=1;size=10;fillColor=#DAE8FC;strokeColor=#6C8EBF;",
    "compute": "rounded=1;whiteSpace=wrap;html=1;fillColor=#D5E8D4;strokeColor=#82B366;",
    "ext": "rounded=1;whiteSpace=wrap;html=1;fillColor=#F5F5F5;strokeColor=#666666;",
    "alert": "rounded=1;whiteSpace=wrap;html=1;fillColor=#F8CECC;strokeColor=#B85450;",
    "group": "rounded=0;whiteSpace=wrap;html=1;fillColor=none;dashed=1;verticalAlign=top;align=left;spacingLeft=6;",
    "decision": "rhombus;whiteSpace=wrap;html=1;fillColor=#E1D5E7;strokeColor=#9673A6;",
}


class Diagram:
    def __init__(self, name: str):
        self.name = name
        self.cells: list[str] = []
        self.n = 2

    def node(self, label, x, y, w=150, h=60, kind="aws", parent="1") -> str:
        cid = f"n{self.n}"
        self.n += 1
        self.cells.append(
            f'<mxCell id="{cid}" value="{escape(label, {chr(34): "&quot;"})}" style="{STYLE[kind]}" vertex="1" parent="{parent}">'
            f'<mxGeometry x="{x}" y="{y}" width="{w}" height="{h}" as="geometry"/></mxCell>')
        return cid

    def edge(self, src, dst, label="", dashed=False) -> None:
        cid = f"e{self.n}"
        self.n += 1
        style = "edgeStyle=orthogonalEdgeStyle;rounded=0;html=1;endArrow=block;" + ("dashed=1;" if dashed else "")
        self.cells.append(
            f'<mxCell id="{cid}" value="{escape(label, {chr(34): "&quot;"})}" style="{style}" edge="1" parent="1" source="{src}" target="{dst}">'
            f'<mxGeometry relative="1" as="geometry"/></mxCell>')

    def write(self) -> None:
        xml = (
            '<mxfile host="build_drawio.py"><diagram name="' + self.name + '" id="' + self.name + '">'
            '<mxGraphModel dx="1400" dy="900" grid="1" gridSize="10" guides="1" tooltips="1" connect="1" '
            'arrows="1" fold="1" page="1" pageScale="1" pageWidth="1654" pageHeight="1169" math="0" shadow="0">'
            '<root><mxCell id="0"/><mxCell id="1" parent="0"/>' + "".join(self.cells) +
            "</root></mxGraphModel></diagram></mxfile>\n")
        (OUT / f"{self.name}.drawio").write_text(xml, encoding="utf-8")


def architecture():
    d = Diagram("architecture")
    ext = d.node("External systems", 20, 200, kind="ext")
    s3d = d.node("S3 data bucket<br>raw/ processed/ error/<br>archive/ temp/<br>(versioned, SSE-KMS)", 220, 180, 170, 100, "store")
    eb = d.node("EventBridge rule<br>per dataset (raw/&lt;ds&gt;/)", 450, 120, 170)
    sch = d.node("EventBridge Scheduler<br>(Asia/Tokyo)", 450, 260, 170)
    dlq = d.node("SQS DLQ", 450, 400, 120, 50, "store")
    sfn = d.node("Step Functions<br>generic ingest workflow", 680, 190, 180, 70, "compute")
    glue = d.node("Glue job per dataset<br>Python Shell / Spark 6.0<br>(shared scripts + config)", 920, 180, 190, 90, "compute")
    s3e = d.node("S3 etl bucket<br>scripts/ libraries/ config/ sql/ certs/", 920, 40, 190, 70, "store")
    sm = d.node("Secrets Manager<br>(TiDB, HMAC)", 1160, 60, 150, 60)
    tidb = d.node("TiDB<br>stg_* → target<br>etl_* history", 1160, 190, 150, 90, "store")
    sns = d.node("SNS alerts", 920, 360, 150, 50, "alert")
    cw = d.node("CloudWatch<br>Logs / Alarms", 1160, 340, 150, 60)
    d.edge(ext, s3d, "PutObject")
    d.edge(s3d, eb, "Object Created")
    d.edge(eb, sfn, "StartExecution")
    d.edge(sch, sfn, "StartExecution")
    d.edge(eb, dlq, "delivery failure", True)
    d.edge(sch, dlq, "", True)
    d.edge(sfn, glue, "startJobRun.sync")
    d.edge(glue, s3e, "read artifacts")
    d.edge(glue, s3d, "GetObjectVersion / error / archive")
    d.edge(glue, sm, "GetSecretValue")
    d.edge(glue, tidb, "TLS :4000 (PrivateLink)")
    d.edge(sfn, sns, "Catch → NotifyFailure")
    d.edge(glue, sns, "Glue Job State Change", True)
    d.edge(cw, sns, "alarms")
    d.write()


def network():
    d = Diagram("network")
    vpc = d.node("VPC (DNS support + hostnames ON) — no Internet/NAT route", 20, 20, 900, 520, "group")
    az1 = d.node("AZ ap-northeast-1a — private subnet", 40, 70, 400, 300, "group")
    az2 = d.node("AZ ap-northeast-1c — private subnet", 500, 70, 400, 300, "group")
    g1 = d.node("Glue ENIs<br>SG glue (self-ref)", 60, 110, 150, 60, "compute")
    v1 = d.node("VPCE ENI<br>secretsmanager / logs<br>SG vpce :443", 260, 110, 160, 70)
    t1 = d.node("VPCE ENI TiDB<br>SG tidb-vpce :4000", 160, 260, 170, 60)
    g2 = d.node("Glue ENIs", 520, 110, 150, 60, "compute")
    v2 = d.node("VPCE ENI<br>secretsmanager / logs", 720, 110, 160, 70)
    t2 = d.node("VPCE ENI TiDB", 620, 260, 170, 60)
    rt = d.node("Private route table<br>local + S3 prefix list", 60, 420, 200, 60)
    gw = d.node("S3 Gateway endpoint", 320, 420, 170, 60)
    s3 = d.node("Amazon S3", 1000, 420, 140, 60, "store")
    api = d.node("Secrets Manager<br>CloudWatch Logs", 1000, 110, 160, 60)
    nlb = d.node("TiDB Cloud endpoint service", 1000, 260, 170, 60, "ext")
    tidb = d.node("TiDB Cloud Dedicated :4000", 1220, 260, 170, 60, "store")
    for g in (g1, g2):
        d.edge(g, gw, "443")
    d.edge(gw, s3)
    d.edge(g1, v1, "443")
    d.edge(g2, v2, "443")
    d.edge(v1, api)
    d.edge(v2, api)
    d.edge(g1, t1, "4000 TLS")
    d.edge(g2, t2, "4000 TLS")
    d.edge(t1, nlb, "PrivateLink")
    d.edge(t2, nlb, "PrivateLink")
    d.edge(nlb, tidb)
    _ = (vpc, az1, az2, rt)
    d.write()


def dataflow():
    d = Diagram("dataflow")
    f = d.node("S3 object version", 20, 160, 140, 60, "store")
    rd = d.node("Reader<br>CSV/TSV/fixed/ZIP<br>UTF-8 BOM / CP932", 200, 150, 160, 80, "compute")
    rp = d.node("RowProcessor<br>null · transforms · required<br>length · pattern · type · plugin", 400, 150, 200, 80, "compute")
    stg = d.node("stg_&lt;table&gt;<br>(batch_id,row_key)", 650, 100, 160, 70, "store")
    err = d.node("etl_error_detail<br>+ s3 error/…/errors.jsonl", 650, 260, 170, 70, "alert")
    rc = d.node("reconcile<br>COUNT + SUM", 860, 100, 130, 80, "decision")
    fail = d.node("FAILED<br>cleanup staging", 860, 260, 140, 60, "alert")
    pub = d.node("load mode", 1040, 100, 110, 80, "decision")
    sn = d.node("SNAPSHOT<br>table_snapshot + pointer", 1200, 20, 180, 60, "compute")
    up = d.node("UPSERT<br>ON DUPLICATE KEY (source_ts guard)", 1200, 100, 180, 60, "compute")
    ap = d.node("APPEND partition<br>DELETE+INSERT per (date,store)", 1200, 180, 180, 60, "compute")
    ag = d.node("dm_sales_day", 1420, 180, 130, 60, "store")
    ok = d.node("SUCCESS<br>manifest processed/ · archive/", 1420, 40, 170, 60, "compute")
    d.edge(f, rd)
    d.edge(rd, rp)
    d.edge(rp, stg, "valid")
    d.edge(rp, err, "invalid")
    d.edge(stg, rc)
    d.edge(rc, fail, "mismatch")
    d.edge(rc, pub, "ok")
    for t in (sn, up, ap):
        d.edge(pub, t)
    d.edge(ap, ag, "post_publish")
    d.edge(sn, ok)
    d.edge(up, ok)
    d.write()


def sequence():
    d = Diagram("sequence")
    names = ["External", "S3", "EventBridge", "Step Functions", "Glue job", "TiDB"]
    ids = [d.node(n, 20 + i * 190, 20, 150, 40, "ext" if i == 0 else "aws") for i, n in enumerate(names)]
    steps = [(0, 1, "1 PutObject (new version)"), (1, 2, "2 Object Created"), (2, 3, "3 StartExecution"),
             (3, 4, "4 StartJobRun.sync"), (4, 5, "5 lease + register file"), (4, 1, "6 GetObject(version)"),
             (4, 5, "7 stage → reconcile → publish"), (4, 5, "8 batch SUCCESS, release lease"),
             (4, 3, "9 SUCCEEDED")]
    for k, (a, b, label) in enumerate(steps):
        y = 90 + k * 55
        src = d.node("", 85 + a * 190, y, 20, 20, "ext")
        dst = d.node("", 85 + b * 190, y, 20, 20, "ext")
        d.edge(src, dst, label)
    _ = ids
    d.write()


def error_handling():
    d = Diagram("error_handling")
    t = d.node("Trigger (S3 event / schedule)", 20, 40, 180, 60, "ext")
    dlq = d.node("DLQ → alarm → SNS", 20, 180, 180, 60, "alert")
    sf = d.node("Step Functions", 260, 40, 160, 60, "compute")
    r1 = d.node("Retry ConcurrentRuns<br>60s ×1.5, 12×", 260, 180, 160, 60)
    g = d.node("Glue job", 480, 40, 160, 60, "compute")
    w = d.node("LOCK_NOT_ACQUIRED<br>wait 300s, ≤6×", 480, 180, 160, 60)
    ok = d.node("SUCCESS (+ row errors ≤ max_error_rate)", 700, 20, 220, 60, "compute")
    f = d.node("FAILED: staging cleaned,<br>production untouched", 700, 120, 220, 60, "alert")
    n = d.node("SNS: NotifyFailure +<br>Glue State Change", 700, 220, 220, 60, "alert")
    op = d.node("Operator: fix → rerun same input<br>(force_rerun only for SUCCESS files)", 960, 220, 240, 60, "ext")
    d.edge(t, sf)
    d.edge(t, dlq, "delivery fails", True)
    d.edge(sf, r1, "", True)
    d.edge(r1, sf)
    d.edge(sf, g, "startJobRun.sync")
    d.edge(g, w, "", True)
    d.edge(w, sf)
    d.edge(g, ok)
    d.edge(g, f, "CONFIG / INPUT / DATA_QUALITY / DATABASE")
    d.edge(f, n)
    d.edge(n, op)
    d.write()


if __name__ == "__main__":
    for fn in (architecture, network, dataflow, sequence, error_handling):
        fn()
    print("written:", ", ".join(sorted(p.name for p in OUT.glob("*.drawio"))))
