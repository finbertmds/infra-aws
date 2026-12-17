"""Cost model behind docs/07_cost_estimation.md (re-run after changing assumptions/prices).

Unit prices: AWS Price List API, ap-northeast-1, fetched 2026-12-17 (see docs/07 §1).
"""
FX_JPY = 162.01          # 1 USD, ECB reference rate 2026-12-16 (api.frankfurter.dev)
DAYS = 30
P = {
    "glue_dpu_h": 0.44,             # Glue <=5.x ETL and Python Shell, per DPU-hour
    "glue6_dpu_h": 0.308,           # Glue 6.0+ ETL job (Gen2)
    "glue6_flex_dpu_h": 0.203,      # Glue 6.0+ Flex
    "s3_gb_mo": 0.025,              # Standard first 50 TB
    "s3_gb_mo_next": 0.024,         # Standard next 450 TB
    "s3_put_1k": 0.0047,
    "s3_get_10k": 0.0037,
    "sfn_transition": 0.000025,
    "events_per_m": 1.00,           # upper bound (custom/AWS events); S3 events may be free
    "secret_mo": 0.40, "secret_api_10k": 0.05,
    "vpce_az_h": 0.014, "vpce_gb": 0.01,
    "nat_h": 0.062, "nat_gb": 0.062,
    "logs_ingest_gb": 0.76, "logs_store_gb_mo": 0.033, "alarm_mo": 0.10,
    "kms_key_mo": 1.0, "kms_req_10k": 0.03,
    "sqs_per_m": 0.40,
}
HOURS = 730

SCENARIOS = {
    #            files/day, MB/file, runs/day, python-shell runs (DPU, min), spark runs (DPU, min)
    "Small":  dict(files=10,   mb=10,   runs=10,  ps=(8, 0.0625, 5),  sp=(2, 2, 5)),
    "Medium": dict(files=100,  mb=100,  runs=50,  ps=(40, 0.0625, 10), sp=(10, 4, 15)),
    "Large":  dict(files=1000, mb=1024, runs=100, ps=(50, 1, 10),     sp=(50, 10, 30)),
}


def s3_storage(gb):
    first = min(gb, 51200)
    return first * P["s3_gb_mo"] + max(gb - 51200, 0) * P["s3_gb_mo_next"]


def model(s):
    m = {}
    n_ps, dpu_ps, min_ps = s["ps"]
    n_sp, dpu_sp, min_sp = s["sp"]
    m["Glue Python Shell"] = n_ps * DAYS * dpu_ps * max(min_ps, 1) / 60 * P["glue_dpu_h"]
    m["Glue Spark 6.0 (Standard)"] = n_sp * DAYS * dpu_sp * max(min_sp, 1) / 60 * P["glue6_dpu_h"]
    files_mo = s["files"] * DAYS
    gb_mo = files_mo * s["mb"] / 1024
    m["S3 storage (raw+archive, 1st month)"] = s3_storage(gb_mo * 2)
    m["S3 requests"] = files_mo * 5 / 1000 * P["s3_put_1k"] + files_mo * 20 / 10000 * P["s3_get_10k"]
    execs = s["runs"] * DAYS
    m["Step Functions"] = execs * 5 * P["sfn_transition"]
    m["EventBridge (+Scheduler)"] = files_mo / 1e6 * P["events_per_m"]
    m["SQS (DLQ)"] = 0.0
    log_gb = execs * (2 if s["files"] <= 10 else 5 if s["files"] <= 100 else 10) / 1024
    m["CloudWatch Logs + 8 alarms"] = log_gb * P["logs_ingest_gb"] + log_gb * 3 * P["logs_store_gb_mo"] + 8 * P["alarm_mo"]
    m["SNS"] = 0.0
    m["Secrets Manager (2)"] = 2 * P["secret_mo"] + execs * 6 / 10000 * P["secret_api_10k"]
    m["KMS (1 CMK)"] = P["kms_key_mo"] + 50000 / 10000 * P["kms_req_10k"]
    m["VPC interface endpoints (2 x 2 AZ)"] = 2 * 2 * HOURS * P["vpce_az_h"] + log_gb * P["vpce_gb"]
    m["TiDB PrivateLink endpoint (2 AZ) + data"] = 2 * HOURS * P["vpce_az_h"] + gb_mo * P["vpce_gb"]
    m["NAT Gateway"] = 0.0
    m["Data transfer (same region)"] = 0.0
    return m, gb_mo


if __name__ == "__main__":
    rows = {}
    for name, s in SCENARIOS.items():
        rows[name], gb = model(s)
        print(f"{name}: {gb:,.1f} GB/month input")
    items = list(rows["Small"].keys())
    print("| Item | Small | Medium | Large |")
    for it in items:
        print(f"| {it} | " + " | ".join(f"{rows[n][it]:,.2f}" for n in SCENARIOS) + " |")
    for n in SCENARIOS:
        t = sum(rows[n].values())
        print(f"TOTAL {n}: ${t:,.2f}/mo = JPY {t*FX_JPY:,.0f}/mo ; ${t*12:,.0f}/yr = JPY {t*12*FX_JPY:,.0f}/yr")
    nat = HOURS * P["nat_h"]
    print(f"NAT 1 AZ hourly: ${nat:,.2f}/mo (+$0.062/GB)")
    for n, s in SCENARIOS.items():
        n_sp, dpu_sp, min_sp = s["sp"]
        flex = n_sp * DAYS * dpu_sp * min_sp / 60 * P["glue6_flex_dpu_h"]
        old = n_sp * DAYS * dpu_sp * min_sp / 60 * P["glue_dpu_h"]
        print(f"{n}: spark flex ${flex:,.2f} vs glue5 ${old:,.2f}")
    for nodes, lo, hi in [(5, 0.4416, 0.5731)]:
        print(f"TiDB compute {nodes} nodes: ${nodes*HOURS*lo:,.0f} - ${nodes*HOURS*hi:,.0f}/mo")
    for gib in (500, 1500, 3000):
        print(f"TiDB storage {gib} GiB: ${gib*HOURS*0.000196:,.0f} - ${gib*HOURS*0.000236:,.0f}/mo")
