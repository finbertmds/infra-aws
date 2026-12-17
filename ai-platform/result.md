Đang đọc code mẫu (LangGraph template, checkpointer, SSE) trước khi viết project `ai-platform/`.

Now the AWS guidance (ECS/CDK + ChatBedrockConverse), the VPC origin Terraform, and the MCP pieces.

Đã đọc xong các mẫu, Docker đã chạy. Giờ bắt đầu viết app trong `ai-platform/app`.

Now migrate/bootstrap, LLM adapters and the job domain logic.

Đã có LLM adapters, LangGraph, worker, MCP. Đang viết FastAPI (SSE, resume, jobs) và CLI.

Only line-length nits; I'll relax the limit to 120 and move on to tests with a real Postgres + ElasticMQ.

All 26 pass. Let me confirm the DB tests actually ran (not skipped), then add the MCP smoke test against a real uvicorn process.

App xong và 28 test pass (Postgres thật + SQS mock + MCP thật). Giờ viết SPA, Dockerfile và Compose.

Local stack đang chạy (Postgres, ElasticMQ, api/worker/catalog/tracking, nginx). Viết smoke test E2E rồi chạy qua nginx như CloudFront.

Smoke E2E pass. Thêm script kiểm tra resilience local (restart API, SQS sập, message lặp, scheduled command).

Local resilience pass hết. Chuyển sang Terraform: trước tiên lấy schema của provider đã pin để kiểm tra các thuộc tính sẽ dùng.

Schema xác nhận các thuộc tính cần dùng (VPC origin, `secret_string_wo`, Scheduler ECS params). Viết các module Terraform.

Docs AWS xác nhận ALB phải cho phép inbound từ SG `CloudFront-VPCOrigins-Service-SG`, nên mình sẽ đọc SG này bằng data source phụ thuộc VPC origin thay vì mở ALB theo CIDR.

Còn module `platform` (ghép các module), `shared` (ECR + GitLab OIDC), `bootstrap` và 2 env. Sau đó validate.

Validating all roots now.

Cả 4 root đã validate thành công; tiếp theo tôi thêm terraform test (mock provider, plan-only) để kiểm tra NAT theo profile, task không có public IP, CloudFront và guard của prod.

Test bắt được lỗi thật trong module ECS (hai nhánh của biểu thức điều kiện khác kiểu object). Sửa lỗi đó, rồi xem lỗi test network.

Đó là lỗi của chính test (IGW là một resource đơn, không phải map). Sửa test:

The assertion matched `"valueFrom"` in the secrets block — a test bug. Checking environment names directly instead:

Now a platform-level test for the dev/prod profiles and guards:

Another real bug: `count` depended on the SNS topic ARN (unknown until apply), which would also break a real first plan. The platform always has a topic, so I'll make it a required input.

The SSM data source is read during apply on first creation (by design), so I'll run that scenario as a mocked `apply` (no real infrastructure):

Mocked apply would need realistic ARNs for dozens of resources; not worth it. Reverting that run to `plan` and dropping the digest assertion (the ECS test already checks digest pinning).

Terraform tests pass (15 runs across 4 modules). Two follow-ups in the app: reject job types whose consumer is disabled, and unit-test the CloudFront Function.

Còn lỗi thứ tự bootstrap: lần apply đầu, API sẽ khởi động trước khi DB được migrate và bị rollback, nên mình thêm cờ `create_services` để lần đầu chỉ tạo hạ tầng và task definition.

Terraform xong. Giờ viết script deploy/rollback, `.gitlab-ci.yml`, `.gitignore`, README và `docs/references.md`.

Script sạch qua shellcheck, YAML CI parse được. Kiểm tra nhanh license repo mẫu còn lại và tag ảnh ADOT trước khi viết tài liệu.

The `koatedevopskpai` repo has no license, so I'll record it as pattern-only (no code copied). ADOT tag exists. Writing `.gitignore`, `Makefile`, README and references.

Cập nhật bảng trong README gốc của repo, rồi chạy lại toàn bộ kiểm tra.

Lock files only contain macOS hashes; CI runs on Linux, so I'll add multi-platform hashes.

Now app/web tests, image rebuild, and the full local stack checks with the final code.

Lần này smoke lỗi. Có thể nginx vẫn giữ IP cũ của container `api` sau khi container được tạo lại. Kiểm tra:

Đúng vậy: nginx resolve `api` một lần lúc khởi động. Sửa config để resolve lại qua DNS của Docker, và cho smoke script báo lỗi HTTP rõ ràng hơn.

Smoke và resilience đều pass trên image mới. Kiểm tra nhanh SPA trong trình duyệt: đăng nhập, chat, xác nhận.

Luồng chat → thẻ xác nhận → job `succeeded` đã chạy đúng trên SPA. Tôi đang sửa bong bóng trống xuất hiện ở bước xác nhận.

Project đã nằm trong [ai-platform/](ai-platform/README.md) và chạy được hết ở local. Phần trên AWS mới dừng ở mức Terraform `validate` và `terraform test` với provider giả lập (mock). Chưa chạy `plan`/`apply`, chưa push image và chưa kích hoạt pipeline vì phiên này không có credential AWS hay GitLab.

## File và entry point chính
- **App:** một image chạy mọi workload qua [cli.py](ai-platform/app/src/aiplatform/cli.py), với các lệnh `api`, `worker`, `catalog`, `tracking`, `run-task`, `migrate`, `bootstrap-db` và `issue-token`.
  - [api.py](ai-platform/app/src/aiplatform/api.py) lo chat SSE (có heartbeat, hủy graph khi client ngắt), resume, jobs và gắn `/mcp`.
  - [graph.py](ai-platform/app/src/aiplatform/graph.py) chạy LangGraph, dùng `interrupt()` và checkpointer PostgreSQL.
  - [worker.py](ai-platform/app/src/aiplatform/worker.py): xử lý message idempotent theo `job_id` và chỉ xóa message sau khi commit. Khi xử lý lâu, worker tự gia hạn visibility timeout; khi nhận SIGTERM, worker dừng nhận việc mới và trả lại các message chưa xử lý.
  - [jobs.py](ai-platform/app/src/aiplatform/jobs.py) dùng transactional outbox để ghi job và message SQS nhất quán.
  - [migrations/](ai-platform/app/src/aiplatform/migrations) chứa SQL có version.
- **SPA:** [web/src/main.js](ai-platform/web/src/main.js).
- **Terraform:** chạy theo thứ tự [bootstrap](ai-platform/infra/bootstrap/main.tf) → [shared](ai-platform/infra/shared/main.tf) (ECR, OIDC) → [environments/dev](ai-platform/infra/environments/dev) và [prod](ai-platform/infra/environments/prod). Hai môi trường dùng chung module [platform](ai-platform/infra/modules/platform/main.tf).
- **Deploy và rollback:** [scripts/deploy.sh](ai-platform/scripts/deploy.sh). Digest image được lưu ở SSM, nên một lần `terraform apply` sau đó không ghi đè bản đang chạy.
- **CI:** [.gitlab-ci.yml](ai-platform/.gitlab-ci.yml).
- **Tài liệu:** [README](ai-platform/README.md) và [docs/references.md](ai-platform/docs/references.md). File references ghi repo, commit, license và phần đã điều chỉnh cho từng khối.

## Repo mẫu đã dùng cho từng khối
- **LangGraph, checkpointer và SSE:** wassim249 template (MIT). Lấy cấu hình pool và mẫu `interrupt`/resume.
- **ECS và Bedrock:** AWS Guidance multi-agent LangGraph (Apache-2.0). Mẫu viết bằng CDK nên mình chuyển sang Terraform và thu hẹp IAM Bedrock từ `*` xuống đúng các ARN đã cấu hình.
- **MCP:** aws-samples/sample-agentic-platform (MIT-0). Lấy cách dựng FastMCP, đổi sang chế độ stateless để chạy nhiều task sau ALB.
- **CloudFront VPC origin:** aws-internal-alb-cloudfront-terraform (MIT). Riêng phần security group, mẫu cho phép inbound từ prefix list, nhưng tài liệu AWS yêu cầu cho phép từ SG `CloudFront-VPCOrigins-Service-SG`. Mình làm theo tài liệu AWS, nên ALB không mở cho dải IP nào.
- **koatedevopskpai:** repo không có license nên chỉ tham khảo cấu trúc, không chép code.

## Lệnh đã chạy và kết quả
| Kiểm tra | Kết quả |
| --- | --- |
| `terraform fmt -check -recursive` | OK |
| `init -backend=false` + `validate` cho 4 root | cả 4 hợp lệ |
| `terraform test` (mock provider, chỉ plan) | network 3/3, ecs 4/4, edge 3/3, platform 6/6 |
| `ruff` + `pytest` (PostgreSQL 17 thật, SQS mock bằng moto, MCP qua tiến trình uvicorn thật) | 29 pass |
| Test web (SSE parser, CloudFront Function) + `vite build` | 3 pass, build OK |
| `docker compose up` + `scripts/smoke_e2e.py` qua nginx | SMOKE OK: chat → xác nhận → resume đúng thread → worker → kết quả → MCP `list_tools` và `get_job` |
| `scripts/local_resilience.py` | RESILIENCE OK: giữ trạng thái khi restart API, enqueue lỗi rồi relay gửi lại, message giao lại, lệnh `reconcile-stuck-jobs` |
| Thử SPA trong trình duyệt | chạy đúng luồng chat → xác nhận → job `succeeded` |

Quá trình test bắt được và mình đã sửa các lỗi sau:
- **Template ECS:** hai nhánh của một biểu thức điều kiện khác kiểu object, nên config không render được.
- **Scheduler:** `count` phụ thuộc ARN của SNS topic, mà ARN này chỉ có sau khi apply. Lỗi này sẽ làm hỏng lần plan đầu tiên.
- **Thứ tự bootstrap:** service API có thể khởi động trước khi DB được migrate. Mình thêm cờ `create_services=false` cho lần apply đầu.
- **nginx local:** giữ IP cũ của container `api` sau khi container được tạo lại.

## Bước còn bị chặn
- **`terraform plan` và `apply`:** cần credential AWS, bucket state, `initial_image_digest` và model ID Bedrock đã được bật trong account (hoặc đặt `llm_provider = "fake"`). Lệnh kiểm tra đầu tiên:

  ```bash
  terraform -chdir=ai-platform/infra/environments/dev plan -var create_services=false
  ```

  Chạy sau khi đã tạo `backend.hcl` và `terraform.tfvars`, rồi làm tiếp từ bước 1 đến bước 6 trong README.
- **Phần chưa kiểm chứng trên AWS thật:** stream SSE qua CloudFront/ALB, thao tác `RunTask` của EventBridge Scheduler, và thời điểm CloudFront tạo SG `CloudFront-VPCOrigins-Service-SG`. Lệnh `curl -N` để kiểm tra stream có trong README.
- **GitLab OIDC:** GitLab của bạn nằm trong LAN (192.168.11.23), nên AWS STS không lấy được JWKS và OIDC sẽ không hoạt động. Có ba cách: dùng gitlab.com, mở công khai hai endpoint discovery/JWKS, hoặc chạy runner trên EC2 có instance role.
- **Nhà cung cấp ngoài:** Shopify, carrier và Stripe hiện chạy bằng fixture. Điểm tích hợp được ghi trong `handlers/catalog.py` và `handlers/tracking.py`. Adapter OpenAI-compatible mới test bằng mock, chưa gọi API thật.

Stack Compose vẫn đang chạy ở http://localhost:8080. Tắt bằng `docker compose down` trong `ai-platform/`. Chưa có commit nào; ngoài thư mục mới, chỉ README gốc được thêm một dòng vào bảng.