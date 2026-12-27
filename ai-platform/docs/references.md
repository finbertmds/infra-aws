# Nguồn tham chiếu theo từng khối

Các repo mẫu được clone nông (`--depth 1`) ngày 2026-12-18 để đọc. Không có repo nào được vendor vào project: mọi file ở đây được viết lại, chỉ tái sử dụng pattern hoặc đoạn cấu hình ngắn đã ghi rõ bên dưới.

| Repo | Commit | License | Cách dùng |
| --- | --- | --- | --- |
| [wassim249/fastapi-langgraph-agent-production-ready-template](https://github.com/wassim249/fastapi-langgraph-agent-production-ready-template) | `fe052a7c6acf692c05ca0e0a50c0ff2ffba448b7` | MIT | Pattern và cấu hình pool |
| [aws-solutions-library-samples/guidance-for-multi-agent-orchestration-langgraph-on-aws](https://github.com/aws-solutions-library-samples/guidance-for-multi-agent-orchestration-langgraph-on-aws) | `6672e6434115367c0846a527ad946ac8857a2627` | Apache-2.0 | Pattern CDK, chuyển sang Terraform |
| [aws-samples/sample-agentic-platform](https://github.com/aws-samples/sample-agentic-platform) | `d94cc2fe58f530e47a1c51e032fa30f269690198` | MIT-0 | Pattern FastMCP |
| [SinghSarabpreet05/aws-internal-alb-cloudfront-terraform](https://github.com/SinghSarabpreet05/aws-internal-alb-cloudfront-terraform) | `c556e7929893f1abccde29f630c86b97f2c644a5` | MIT | Resource `aws_cloudfront_vpc_origin` |
| [koatedevopskpai/agentic-platform-aws](https://github.com/koatedevopskpai/agentic-platform-aws) | `99a87099f832f673bf71a6918bc5ce549b85d596` | không có license | Chỉ tham khảo cấu trúc, không chép code |
| [Fahari04/ai-platform-aws](https://github.com/Fahari04/ai-platform-aws) | (khung sườn) | không có license | Không dùng: chỉ có VPC + cluster rỗng |
| `infra-aws/glue/infra` (workspace này) | — | — | Bố cục bootstrap / modules / environments, state bucket |

## FastAPI, LangGraph, Bedrock

| Phần trong project | Nguồn | Tái sử dụng | Điều chỉnh |
| --- | --- | --- | --- |
| `app/src/aiplatform/db.py` | wassim249 `app/core/langgraph/graph.py` (`_get_connection_pool`) | `AsyncConnectionPool` với `autocommit=True`, `prepare_threshold=None`, `row_factory=dict_row`; không chạy tiếp khi thiếu checkpointer | Một pool cho cả checkpointer và query; pool riêng cho worker/run-task; không dùng RDS Proxy vì session bị pin |
| `app/src/aiplatform/graph.py` | wassim249 `graph.py` + `tools/ask_human.py` | `AsyncPostgresSaver`, `interrupt()` + `Command(resume=...)`, kiểm tra `state.next` / `tasks[].interrupts` | Graph route → read_tool / write_tool → respond; resume nhận `{"approved": bool}` qua endpoint riêng, user id lấy từ token chứ không từ state; idempotency key cho tool ghi |
| `app/src/aiplatform/migrate.py` | wassim249 gọi `checkpointer.setup()` khi tạo graph | `AsyncPostgresSaver.setup()` | Chuyển sang bước `migrate` riêng (role master), API chạy bằng role runtime không có DDL; thêm GRANT, advisory lock, bảng `schema_migrations` |
| `app/src/aiplatform/api.py` (SSE) | wassim249 `app/api/v1/chatbot.py` (`StreamingResponse`, `text/event-stream`) | Định dạng `data:` JSON | Thêm `event:` (thread/token/confirm/done/error), heartbeat `: ping` 15 s, hủy graph khi client ngắt kết nối, `Cache-Control: no-store` |
| `app/src/aiplatform/llm/bedrock.py` | Guidance `agents/*` dùng `ChatBedrockConverse`; AWS docs Converse/ConverseStream | Converse API | Gọi boto3 `converse_stream` trực tiếp (không qua LangChain), đọc stream trong thread; model ID/inference profile lấy từ cấu hình |
| `app/src/aiplatform/llm/openai_compat.py` | wassim249 dùng `langchain-openai` (contract OpenAI Chat Completions) | Contract `/chat/completions` streaming | Adapter httpx tối giản, dùng chung cho endpoint OpenAI-compatible |
| IAM Bedrock (`infra/modules/ecs`) | Guidance `infra/lib/ecs-stack.ts` (`bedrock:InvokeModel*` trên `*`) | Action list | Thu hẹp resource về ARN model/inference profile đã cấu hình; bỏ quyền Bedrock khỏi execution role |

## MCP

| Phần | Nguồn | Tái sử dụng | Điều chỉnh |
| --- | --- | --- | --- |
| `app/src/aiplatform/mcp_server.py` | sample-agentic-platform `src/agentic_platform/mcp_server/bedrock_kb_mcp_server/server.py` | `FastMCP` + `@mcp.tool()` mỏng gọi logic nghiệp vụ | Streamable HTTP gắn vào API (`/mcp`), `stateless_http=True` + `json_response=True` để chạy nhiều task sau ALB; bearer auth + 401 kèm `resource_metadata` (RFC 9728, `/.well-known/oauth-protected-resource`) |
| Cách khai báo tool | koatedevopskpai `01-multi-agent-orchestration/src/mcp_server.py` | Chỉ tham khảo (không license) | — |

## Hạ tầng

| Module | Nguồn | Tái sử dụng | Điều chỉnh / lý do |
| --- | --- | --- | --- |
| `modules/edge` (VPC origin) | aws-internal-alb-cloudfront-terraform `terraform/cloudfront.tf` | Khối `aws_cloudfront_vpc_origin` (`vpc_origin_endpoint_config`, `origin_ssl_protocols`) và `vpc_origin_config` trong distribution | `http-only` tới ALB nội bộ; thêm `origin_read_timeout`/keepalive cho SSE; cache policy riêng cho API |
| `modules/edge` (SG của ALB) | Mẫu dùng prefix list `com.amazonaws.<region>.cloudfront.origin-facing` | — | **Không dùng**: [AWS docs – Restrict access with VPC origins](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-vpc-origins.html) yêu cầu cho phép inbound từ SG `CloudFront-VPCOrigins-Service-SG` mà CloudFront tạo sau khi tạo VPC origin. Data source đọc SG đó có `depends_on` VPC origin, nên lần apply đầu nó được đọc trong lúc apply. ALB không bao giờ mở theo CIDR |
| `modules/edge` (SPA, OAC, WAF, ACM) | AWS docs: OAC cho S3, managed cache/origin-request policies, WAF scope CLOUDFRONT tại us-east-1 | — | Mẫu không có các phần này. Cache policy API gồm `Authorization` trong cache key (TTL 0/0/1) vì CloudFront chỉ forward header này khi nó nằm trong cache policy; origin trả `no-store` |
| `modules/alb` | Guidance `infra/lib/load-balancer-stack.ts`; mẫu VPC origin `alb.tf` | Listener rule theo path pattern | Một rule cho `/api`, `/api/*`, `/mcp`, `/mcp/*`, `/.well-known/*`; default 404; `idle_timeout` 120 s > heartbeat |
| `modules/ecs` | Guidance `infra/lib/ecs-stack.ts`; koatedevopskpai `modules/ecs-agent/main.tf` (pattern cluster + execution/task role tách nhau) | Fargate awsvpc, Container Insights | Viết lại bằng Terraform: một image theo digest cho mọi workload, role task theo workload, secrets do ECS inject, circuit breaker + rollback, autoscaling CPU/request cho API |
| Autoscaling theo backlog | [AWS docs – scaling based on SQS](https://docs.aws.amazon.com/autoscaling/ec2/userguide/as-using-sqs-queue.html) (backlog per instance) | Công thức backlog / task | Mẫu không có. Dùng step scaling + alarm metric math `FILL()`/`IF()` để xử lý thiếu metric và mẫu số 0 |
| `modules/database` | Workspace `explore-aws/rds/main.tf` | `manage_master_user_password`, `storage_encrypted`, `publicly_accessible = false` | Thêm Multi-AZ, deletion protection, final snapshot, `rds.force_ssl`, secret runtime ghi bằng `secret_string_wo` + ephemeral `random_password` (Terraform ≥ 1.11) để giá trị không vào state |
| `modules/queues` | — (mẫu dùng AppSync/DynamoDB) | — | Theo AWS docs SQS: SSE-SQS, DLQ, `redrive_allow_policy`, policy chặn non-TLS |
| `modules/scheduler` | koatedevopskpai `modules/eventbridge/main.tf` (EventBridge rule → target) | Chỉ tham khảo | Dùng EventBridge **Scheduler** (`aws_scheduler_schedule` với `ecs_parameters`); IAM `ecs:RunTask` theo family + điều kiện cluster, `iam:PassRole` với `iam:PassedToService`; retry + DLQ; rule "ECS Task State Change" exitCode ≠ 0 |
| `modules/observability` | — | — | Alarm ALB 5xx, target health, SQS age, DLQ, RDS → SNS |
| ADOT/X-Ray (tùy chọn) | [AWS Distro for OpenTelemetry – ECS](https://aws-otel.github.io/docs/setup/ecs) | Sidecar `aws-otel-collector` với `/etc/ecs/ecs-default-config.yaml` | Bật bằng `enable_xray`; app export OTLP HTTP tới `localhost:4318` |
| `bootstrap/` | Workspace `glue/infra/bootstrap/main.tf` | State bucket: versioning, SSE-KMS, public access block, lifecycle, `prevent_destroy` | Thêm policy chặn non-TLS; backend `use_lockfile = true` |
| `modules/ci_access` | [AWS docs – Dùng IAM role với access key](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-role.html) | IAM user chỉ có `sts:AssumeRole` | Tách role build/plan/deploy-dev/deploy-prod; plan chỉ ghi `*.tflock`; access key tạo tay, không nằm trong state |

## Quyết định không có trong repo mẫu

- **Nơi giữ image digest:** SSM Parameter `/<project>/<env>/image-digest` do CI ghi. Terraform đọc parameter này để render task definition, nên một lần `apply` sau đó không đưa service về bản cũ (Terraform vẫn sở hữu task definition và service).
- **Outbox thay vì gửi SQS trong transaction:** job và outbox được ghi trong cùng transaction. API gửi ngay; task `relay-outbox` (5 phút) và vòng relay trong API gửi lại những gì còn tồn.
- **Lần apply đầu:** `create_services = false` tạo hạ tầng + task definition để chạy `bootstrap-db` và `migrate` trước khi service khởi động.
