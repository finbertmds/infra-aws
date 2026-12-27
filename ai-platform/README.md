# AI Platform trên AWS (ECS Fargate, LangGraph, Bedrock, MCP)

Bản triển khai chạy được cho kiến trúc "AI Platform Architecture on AWS": CloudFront → ALB nội bộ → API trên Fargate (FastAPI + LangGraph + MCP) → Bedrock và RDS PostgreSQL, SQS worker, task chạy theo lịch EventBridge Scheduler, GitLab CI dùng OIDC. Region mặc định là `ap-northeast-1` và đổi được qua biến `region`. Nguồn mẫu cho từng khối nằm trong [docs/references.md](docs/references.md).

```mermaid
flowchart LR
  U[Trình duyệt / MCP client] -->|HTTPS| CF[CloudFront + WAF]
  CF -->|/* OAC| S3[(S3 SPA)]
  CF -->|/api /mcp /.well-known<br/>VPC origin| ALB[ALB nội bộ]
  subgraph VPC [VPC 2 AZ]
    subgraph app [Private app subnets]
      ALB --> API[api: FastAPI, SSE, LangGraph, MCP]
      W[worker / catalog / tracking]
      RT[run-task]
    end
    subgraph db [Isolated DB subnets]
      RDS[(RDS PostgreSQL 17)]
    end
    NAT[NAT] 
  end
  API -->|Converse / ConverseStream| BR[Bedrock]
  API -->|outbox → SendMessage| SQS[(SQS + DLQ)]
  SQS --> W
  API & W & RT --> RDS
  SCH[EventBridge Scheduler] -->|RunTask| RT
  RT --> SQS
  API -.->|nhà cung cấp ngoài| NAT
  GL[GitLab CI] -->|OIDC| IAM[IAM roles] --> ECR[(ECR)]
```

## Cấu trúc thư mục

```text
ai-platform/
├── app/                       # Python package `aiplatform`: một image cho mọi workload
│   ├── Dockerfile
│   ├── src/aiplatform/
│   │   ├── api.py             # FastAPI: /healthz, chat SSE, resume, jobs, /.well-known, gắn /mcp
│   │   ├── graph.py           # LangGraph: route → read_tool | write_tool(interrupt) → respond
│   │   ├── lookups.py         # tool chỉ đọc cho chat: sản phẩm, vận đơn, kết quả báo cáo
│   │   ├── mcp_server.py      # FastMCP Streamable HTTP (stateless) + bearer auth
│   │   ├── jobs.py            # nghiệp vụ job + transactional outbox (dùng chung API/graph/MCP)
│   │   ├── worker.py          # consumer SQS: idempotent, heartbeat visibility, SIGTERM
│   │   ├── handlers/          # generate_report, catalog_sync, tracking_ingest
│   │   ├── tasks.py           # run-task: reconcile-stuck-jobs, relay-outbox, seed-demo
│   │   ├── migrate.py         # bootstrap-db + migrate (SQL có version + checkpointer)
│   │   ├── migrations/*.sql
│   │   ├── llm/               # bedrock (Converse), openai_compat, fake (deterministic)
│   │   └── cli.py             # entry point: api|worker|catalog|tracking|run-task|migrate|bootstrap-db|issue-token
│   └── tests/                 # unit, luồng E2E với PostgreSQL thật + moto SQS, MCP smoke
├── web/                       # SPA Vite: chat SSE, thẻ xác nhận, gửi/xem job
├── local/                     # nginx (thay CloudFront khi chạy local), ElasticMQ (SQS)
├── compose.yaml, .env.example
├── infra/
│   ├── bootstrap/             # S3 remote state (state local)
│   ├── shared/                # ECR + GitLab OIDC + role CI
│   ├── modules/               # network, database, queues, alb, ecs, scheduler, edge, observability, platform, ci_oidc
│   └── environments/{dev,prod}/
├── scripts/                   # deploy.sh, smoke_e2e.py, local_resilience.py
├── docs/references.md
└── .gitlab-ci.yml
```

## Chạy local

Cần Docker, [uv](https://docs.astral.sh/uv/) và Node 20 trở lên. Bản local dùng adapter LLM deterministic (`LLM_PROVIDER=fake`), PostgreSQL 17 và ElasticMQ (API giống SQS). nginx đóng vai CloudFront với cùng quy tắc đường dẫn.

```bash
cp .env.example .env
```

```bash
(cd web && npm ci && npm run build)
```

```bash
docker compose up -d --build
```

Mở http://localhost:8080, nhập một user id rồi gõ `tạo báo cáo 3 ngày` và bấm **Xác nhận**. Job sẽ chuyển sang `succeeded` trong bảng Jobs. Dịch vụ `migrate` chạy `bootstrap-db` rồi `migrate` trước khi api, worker, catalog và tracking khởi động.

```bash
uv run --project app python scripts/smoke_e2e.py --base-url http://localhost:8080
```

```bash
uv run --project app python scripts/local_resilience.py
```

```bash
docker compose run --rm run-task reconcile-stuck-jobs
```

Smoke test kiểm tra luồng chat (SSE) → thẻ xác nhận → resume đúng thread → tạo job → worker xử lý → đọc kết quả, rồi MCP `list_tools` + `get_job`. Script resilience kiểm tra việc khởi động lại API, mất SQS khi enqueue, message giao lại và lệnh chạy theo lịch.

Chạy test ứng dụng với một PostgreSQL tạm (cổng 55432):

```bash
make test-db
```

```bash
make test
```

### Câu hỏi mẫu cho chat

Việc chọn hành động dựa vào từ khóa (`classify` trong `graph.py`), giống nhau ở local và AWS. Model chỉ viết câu trả lời.

| Câu hỏi | Hành động |
| --- | --- |
| `đồng bộ sản phẩm`, `đồng bộ vận chuyển`, `tạo báo cáo 7 ngày` | Tạo job, cần bấm **Xác nhận** |
| `sản phẩm nào hết hàng?`, `MUG-LOGO còn hàng không?`, `danh sách sản phẩm` | Đọc danh mục sản phẩm |
| `đơn SHP-1001 ở đâu?`, `trạng thái vận đơn` | Đọc lịch sử hoặc trạng thái mới nhất của vận đơn |
| `xem báo cáo`, `kết quả báo cáo <8 ký tự đầu của job id>` | Đọc kết quả báo cáo của chính người hỏi |
| `trạng thái job của tôi` | Liệt kê job của chính người hỏi |

Sản phẩm và vận đơn là dữ liệu chung: mọi người dùng đã đăng nhập đều đọc được. Hai bảng này trống cho tới khi job đồng bộ tương ứng chạy xong.

### Chuyển từ local sang Bedrock và SQS thật

- **Bedrock:** đặt `LLM_PROVIDER=bedrock`, `BEDROCK_MODEL_ID=<model hoặc inference profile>` và `BEDROCK_REGION`, rồi cấp credential AWS cho container `api` (ví dụ `AWS_PROFILE` và mount `~/.aws:/home/app/.aws:ro`). Trên AWS, task role cấp quyền nên không cần key.
- **SQS:** bỏ `SQS_ENDPOINT_URL` và đặt `QUEUE_URL_REPORTS`/`QUEUE_URL_CATALOG`/`QUEUE_URL_TRACKING` bằng giá trị từ `terraform output queue_urls`.
- **PostgreSQL:** `DB_HOST`, `DB_SSLMODE=verify-full`, `DB_SSLROOTCERT=/etc/ssl/rds/global-bundle.pem` (đã có sẵn trong image).

## Hợp đồng API (giống nhau ở local và AWS)

| Đường dẫn | Mô tả |
| --- | --- |
| `GET /healthz`, `GET /api/healthz` | Liveness, không chạm DB (ALB health check dùng `/healthz`) |
| `GET /api/readyz` | Kiểm tra DB |
| `POST /api/auth/demo-token` | Chỉ có khi `DEMO_AUTH=true` (dev). Prod: `aiplatform issue-token <user>` |
| `POST /api/chat` | SSE: `thread`, `token`…, `confirm`?, `done` hoặc `error`; heartbeat `: ping` mỗi 15 s |
| `POST /api/threads/{id}/resume` | `{"approved": bool}`, SSE; chỉ chủ thread mới gọi được (404 nếu không phải) |
| `GET /api/threads`, `GET /api/threads/{id}` | Lịch sử từ checkpointer PostgreSQL và interrupt đang chờ |
| `POST /api/jobs`, `GET /api/jobs`, `GET /api/jobs/{id}` | `idempotency_key` tùy chọn; job chỉ trả về cho chủ sở hữu |
| `GET /.well-known/oauth-protected-resource` | Metadata cho MCP client (RFC 9728) |
| `/mcp`, `/mcp/` | MCP Streamable HTTP, tool `list_my_jobs`, `get_job`; bắt buộc bearer token |

## Triển khai lên AWS

### Input bắt buộc

| Input | Ở đâu | Ghi chú |
| --- | --- | --- |
| Account ID | `allowed_account_ids` trong tfvars | Chặn apply nhầm account |
| Tên bucket state | `infra/bootstrap` `state_bucket_name` | Duy nhất toàn cầu |
| ECR URL, digest image đầu tiên | `image_repository_url`, `initial_image_digest` | Lấy sau bước 3 |
| Bedrock | `bedrock_model_id`, `bedrock_resource_arns` | Model/inference profile đã được bật trong account; ARN của profile và của foundation model ở mọi region mà profile định tuyến tới. Chưa có thì đặt `llm_provider = "fake"` |
| GitLab | `gitlab_url`, `gitlab_audience`, `gitlab_project_path` | Issuer phải truy cập được từ AWS (xem lưu ý GitLab) |
| Domain (tùy chọn) | `domain_name`, `hosted_zone_id`, `landing_domain_name` | ACM tạo ở us-east-1, có bản ghi alias Route 53 |
| Email cảnh báo (tùy chọn) | `alarm_emails` | Cần xác nhận subscription SNS |

Password và API key không nằm trong tfvars, state hay output. Password của role DB runtime và khóa ký token được sinh bằng ephemeral `random_password` rồi ghi vào Secrets Manager qua `secret_string_wo`. Master password do RDS quản lý. ECS inject các secret này lúc task khởi động. Nếu dùng OpenAI, tự tạo secret rồi truyền ARN vào `openai_api_key_secret_arn`.

### Trình tự bootstrap (một lần)

Các bước 1–3 dùng credential quản trị. Từ bước 4, CI có thể đảm nhận.

1. **State backend** (state local):

   ```bash
   terraform -chdir=infra/bootstrap init
   ```

   ```bash
   terraform -chdir=infra/bootstrap apply -var state_bucket_name=<org>-tfstate-ai-platform
   ```

2. **ECR và role CI**: tạo `infra/shared/backend.hcl` từ `backend.hcl.example` (key `ai-platform/shared/terraform.tfstate`) và `terraform.tfvars` từ file mẫu.

   ```bash
   terraform -chdir=infra/shared init -backend-config=backend.hcl
   ```

   ```bash
   terraform -chdir=infra/shared apply
   ```

3. **Build và push image đầu tiên**, rồi lấy digest:

   ```bash
   REPO=$(terraform -chdir=infra/shared output -raw ecr_repository_url); aws ecr get-login-password | docker login --username AWS --password-stdin "${REPO%%/*}" && docker buildx build --platform linux/amd64 -t "$REPO:bootstrap" --push app && docker buildx imagetools inspect "$REPO:bootstrap" --format '{{.Manifest.Digest}}'
   ```

4. **Platform, lần apply đầu không có service**: điền `initial_image_digest` vào `infra/environments/dev/terraform.tfvars`, tạo `backend.hcl` (key `ai-platform/dev/terraform.tfstate`).

   ```bash
   terraform -chdir=infra/environments/dev init -backend-config=backend.hcl
   ```

   ```bash
   terraform -chdir=infra/environments/dev apply -var create_services=false
   ```

5. **Bootstrap DB, migrate rồi tạo service** (script chạy `bootstrap-db` và `migrate` bằng ECS task trong private subnet, ghi digest vào SSM, rồi apply với `create_services = true` mặc định):

   ```bash
   (cd web && npm ci && npm run build) && scripts/deploy.sh dev sha256:<digest>
   ```

6. **Smoke test qua CloudFront** (dev có demo login):

   ```bash
   uv run --project app python scripts/smoke_e2e.py --base-url "$(terraform -chdir=infra/environments/dev output -raw public_base_url)" --skip-mcp
   ```

   Prod tắt demo login. Tạo token bằng lệnh `issue-token` với `AUTH_SECRET` lấy từ Secrets Manager, rồi chạy smoke với `SMOKE_TOKEN=<token>`. Chỉ bỏ `--skip-mcp` khi `expose_mcp = true`.

Prod làm theo cùng trình tự trong `infra/environments/prod`. Precondition bắt buộc prod có NAT theo AZ, Multi-AZ, deletion protection, final snapshot, ít nhất 2 task API và tắt demo login.

### Deploy thường ngày và nơi giữ phiên bản

- Terraform sở hữu task definition và service. Digest đã deploy nằm ở SSM `/<project>/<env>/image-digest` do CI ghi. Terraform đọc parameter này khi render task definition, nên một lần `terraform apply` sau đó (đổi cấu hình, thêm queue…) vẫn giữ đúng image đang chạy.
- `scripts/deploy.sh <env> <digest>`: chạy `bootstrap-db` và `migrate` với image mới (task definition tạm, dừng nếu exit code ≠ 0) → ghi SSM → `terraform apply` → chờ service ổn định (circuit breaker tự rollback nếu task không healthy) → sync SPA lên S3 và invalidate `index.html`.
- Migration theo kiểu expand/contract: bản image trước vẫn chạy được với schema mới.

### Rollback image

```bash
aws ecr describe-images --repository-name aip/app --query 'sort_by(imageDetails,&imagePushedAt)[-5:].[imageTags[0],imageDigest]' --output table
```

```bash
scripts/deploy.sh dev sha256:<digest-truoc> --skip-migrations
```

ECR giữ 50 image gần nhất (tag immutable). Nếu circuit breaker đã tự rollback service, SSM vẫn chứa digest lỗi. Chạy lệnh trên với digest cũ để Terraform và SSM khớp lại với service.

### GitLab CI

`.gitlab-ci.yml` gồm các job: `terraform:validate` (fmt, validate, `terraform test`), `app:test` (ruff, pytest với service postgres), `web:test` (test và build), `build-image` (protected ref, role build), `plan:dev`/`plan:prod` (role plan chỉ đọc, chỉ ghi `*.tflock`), và `deploy:dev` (thủ công, nhánh `main` protected) / `deploy:prod` (thủ công, tag `vX.Y.Z` protected). Trust của role giới hạn theo `aud`, `project_path` và ref. Danh sách biến CI/CD nằm ở đầu file.

> **Lưu ý GitLab self-managed trên LAN** (`gitlab/` trong repo này): STS phải tải được `https://<gitlab>/.well-known/openid-configuration` và JWKS qua Internet. GitLab chỉ có trong LAN thì OIDC không hoạt động. Có ba cách: (a) dùng gitlab.com hoặc mở công khai hai endpoint discovery/JWKS qua HTTPS; (b) chạy runner trên EC2 với instance role và áp cùng các policy build/plan/deploy; (c) để `gitlab_project_path = null` và deploy bằng `scripts/deploy.sh` từ máy quản trị.

### Đường kết nối của task (không có public IP)

| Cần làm | Đường đi |
| --- | --- |
| Pull image ECR | `ecr.api` + `ecr.dkr` (interface endpoint) hoặc NAT; layer đi qua S3 gateway endpoint (miễn phí) |
| Inject secret | `secretsmanager` endpoint hoặc NAT (do execution role thực hiện) |
| Gửi log | `logs` endpoint hoặc NAT |
| SQS, Bedrock | `sqs`, `bedrock-runtime` endpoint hoặc NAT |
| ADOT image (`public.ecr.aws`), X-Ray | NAT (hoặc thêm endpoint `xray`) |
| OpenAI/Perplexity/Gemini, Shopify, Stripe… | Chỉ qua NAT (`nat_mode = single` hoặc `per_az`) |
| RDS | Trong VPC; SG của DB chỉ nhận từ SG của workload có `db_access ≠ none` |

`nat_mode = "none"` chỉ hợp lệ khi đủ endpoint `ecr.api`, `ecr.dkr`, `logs`, `secretsmanager`, `sqs` (precondition kiểm tra).

### CloudFront, ALB và SSE

- Behavior mặc định phục vụ SPA từ S3 private (OAC), có CloudFront Function rewrite về `index.html` cho đường dẫn không có phần mở rộng. Function chỉ gắn vào behavior tĩnh.
- `/api`, `/api/*`, `/.well-known/*` (thêm `/mcp`, `/mcp/*` khi `expose_mcp = true`) đi tới ALB nội bộ qua VPC origin. Các behavior này không cache (TTL 0/0/1, origin trả `no-store`), không nén, cho phép mọi method, forward header/cookie/query trừ Host, và đưa `Authorization` vào cache key (CloudFront chỉ forward header này theo cách đó).
- Thứ tự tạo: ALB + listener → VPC origin (cần IGW trong VPC) → CloudFront tạo SG `CloudFront-VPCOrigins-Service-SG` → rule inbound duy nhất của ALB tham chiếu SG đó. ALB không mở cho CIDR nào.
- Timeout: heartbeat 15 s < `origin_read_timeout` 60 s (CloudFront) < `idle_timeout` 120 s (ALB). Kiểm tra stream qua CloudFront:

  ```bash
  curl -N -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d '{"message":"xin chào"}' "$BASE/api/chat"
  ```

  Các sự kiện `event: token` phải xuất hiện dần chứ không dồn cả cục ở cuối. Một yêu cầu chờ xác nhận lâu vẫn nhận `: ping` mỗi 15 s. Muốn kiểm tra riêng ALB, chạy lệnh trên từ một task trong VPC (ECS Exec) với `http://<alb-dns>/api/chat`.

### Mở rộng theo nghiệp vụ

- **Queue mới:** thêm khóa vào `queues`, consumer vào `consumers` (`queue`, `command`, `enabled`), handler vào `app/src/aiplatform/handlers/` và job type vào `JOB_QUEUES`. Terraform tạo queue, DLQ, alarm, service, IAM và biến `QUEUE_URL_<KEY>`. API chỉ nhận job type có consumer đang bật.
- **Lịch mới:** thêm `schedules = { "<task>" = { expression = "cron(...)" } }` và hàm tương ứng trong `tasks.py`. Scheduler chạy `["run-task", "<task>"]` trên cùng image.
- **Worker scale theo backlog:** dùng step scaling theo `FILL(visible,0) / IF(running>0, running, 1)`. Thiếu dữ liệu thì scale in, không bao giờ scale out. `min_count ≥ 1` vì chưa có cơ chế khởi động worker từ 0.

### Tài nguyên phát sinh chi phí

| Tài nguyên | Dev (mặc định) | Prod (mặc định) |
| --- | --- | --- |
| NAT Gateway (giờ + GB) | 1 | 2 |
| Interface endpoint (theo giờ × AZ) | 0 | 6 × 2 AZ |
| RDS PostgreSQL | db.t4g.micro Single-AZ | db.t4g.small Multi-AZ, backup 14 ngày |
| Fargate | api 1 × 0.5 vCPU, worker 1 × 0.25 vCPU, task theo lịch | api 2–6, worker/catalog/tracking mỗi loại ≥ 1 |
| ALB, CloudFront, WAF (Web ACL + rule + request) | có | có |
| Secrets Manager (3 secret), CloudWatch Logs/alarms, Container Insights, SQS, ECR storage | có | có |
| Bedrock | theo token | theo token |

Xóa môi trường dev bằng `terraform -chdir=infra/environments/dev destroy` (dev đặt `force_destroy_buckets = true`, RDS không có final snapshot). Prod có deletion protection.

## Trạng thái kiểm tra

Lệnh và kết quả của lần bàn giao được ghi trong phần tóm tắt của phiên. Chạy lại toàn bộ bằng `make test` (cần `make test-db`) và `make smoke` / `make resilience` khi stack local đang chạy. `terraform plan`, `apply`, push image và pipeline chưa được chạy vì phiên này không có credential AWS hay GitLab.
