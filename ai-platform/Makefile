# Convenience targets; every command is also documented in README.md.
.PHONY: test test-app test-web test-infra fmt up down smoke resilience test-db

test: test-app test-web test-infra

test-db:  ## throwaway PostgreSQL for app tests (port 55432)
	docker run -d --rm --name aip-test-pg -e POSTGRES_PASSWORD=postgres -p 55432:5432 postgres:17-alpine

test-app:
	cd app && uv run ruff check src tests && uv run pytest -q

test-web:
	cd web && npm ci && npm test && npm run build

fmt:
	terraform fmt -recursive infra

test-infra:
	terraform fmt -check -recursive infra
	for r in bootstrap shared environments/dev environments/prod; do terraform -chdir=infra/$$r init -backend=false -input=false >/dev/null && terraform -chdir=infra/$$r validate || exit 1; done
	for m in network ecs edge platform; do terraform -chdir=infra/modules/$$m init -backend=false -input=false >/dev/null && terraform -chdir=infra/modules/$$m test || exit 1; done

up:
	test -f .env || cp .env.example .env
	cd web && npm ci && npm run build
	docker compose up -d --build

down:
	docker compose down

smoke:
	uv run --project app python scripts/smoke_e2e.py --base-url $${BASE_URL:-http://localhost:8080}

resilience:
	uv run --project app python scripts/local_resilience.py
