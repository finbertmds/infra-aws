# AWS Terraform Labs: Data Platform, AI, Kubernetes and GPU

Terraform examples for running data, AI, and container workloads on AWS. The repository covers TiDB, Airbyte, Apache Airflow, Dremio, AWS Glue, Metabase, Amazon Bedrock on ECS Fargate, Minikube on EC2, and a GPU instance for OCR models. It also includes AWS Budgets alerts, an IAM MFA policy, and a self-hosted GitLab setup.

Each directory is a separate project with its own instructions, configuration, and checks. Most guides are written in Vietnamese; the AWS Budgets and Metabase guides are in English.

**Jump to:** [Data platform](#data-platform-on-aws) · [AI and GPU](#ai-and-gpu-workloads) · [Kubernetes and AWS basics](#kubernetes-and-aws-basics) · [Cost and security](#cost-control-and-iam-security) · [GitLab](#self-hosted-gitlab) · [Getting started](#getting-started) · [FAQ](#faq)

## Data platform on AWS

| Project | What it sets up |
| --- | --- |
| [TiDB on EC2](tidb/README.md) | Three-node TiDB lab (1 PD, 1 TiKV, 1 TiDB) with time-boxed sessions |
| [Airbyte on EC2](airbyte/README.md) | Airbyte Community installed with abctl, with an S3 destination |
| [Apache Airflow on EC2](airflow/README.md) | Airflow with CeleryExecutor on Docker Compose and DAGs stored in S3 |
| [Dremio on EC2](dremio/README.md) | Dremio OSS for SQL queries against TiDB and S3 |
| [S3 to TiDB with AWS Glue](glue/README.md) | Step Functions and Glue pipeline that validates, transforms, and loads S3 files into TiDB |
| [Metabase on ECS Fargate](metabase/README.md) | Metabase OSS with RDS PostgreSQL, using separate dev and prod environments |
| [VPC peering between the labs](data-platform-network/README.md) | Peering, routes, and security group rules for TiDB, Airbyte, Airflow, and Dremio, in the same or different accounts |
| [Data platform guides](data-platform-docs/MASTER_PLAN.md) | [Architecture](data-platform-docs/architecture.md), [deployment](data-platform-docs/deployment-guide.md), [integration](data-platform-docs/integration-guide.md), and [cost estimates](data-platform-docs/cost-estimation.md) |

The arrows show which system connects to which:

```mermaid
flowchart LR
  Airflow --> Airbyte
  Airflow --> TiDB
  Airflow --> Dremio
  Airbyte --> TiDB
  Airbyte --> S3[(Amazon S3)]
  Dremio --> TiDB
  Dremio --> S3
  S3 --> Glue[AWS Glue] --> TiDB
```

## AI and GPU workloads

| Project | What it sets up |
| --- | --- |
| [AI platform on ECS Fargate](ai-platform/README.md) | FastAPI, LangGraph, and an MCP server with Amazon Bedrock, RDS PostgreSQL, SQS workers, CloudFront, and GitLab CI through OIDC |
| [GPU lab on EC2](ec2-gpu-lab/README.md) | Temporary `g6.xlarge` instance (NVIDIA L4) with a Deep Learning AMI; the first lab runs Qwen2.5-VL OCR |

## Kubernetes and AWS basics

| Project | What it sets up |
| --- | --- |
| [Kubernetes lab on EC2](kubernetes-lab/README.md) | Ubuntu instance with Docker, Minikube, kubectl, and Helm |
| [Explore AWS with Terraform](explore-aws/README.md) | Four independent beginner labs: EC2, Lambda, DynamoDB, and RDS PostgreSQL |

## Cost control and IAM security

| Project | What it sets up |
| --- | --- |
| [AWS Budgets cost alerts](explore-aws/budgets/README.md) | Monthly USD 20 budget with email alerts for actual and forecasted cost |
| [IAM MFA enforcement](iam-mfa/README.md) | Policy and step-by-step deployment script that require MFA for IAM users |

## Self-hosted GitLab

[GitLab CE on a Mac mini](gitlab/HUONG-DAN.txt) runs GitLab and GitLab Runner with Docker Compose for private repositories and CI/CD over a LAN. It does not use AWS.

## Getting started

1. Pick a project above and open its guide.
2. Install the tools it lists. Most projects need Terraform and AWS CLI v2. Terraform 1.14 or later, below 2.0, meets the version constraint of every stack.
3. Check which AWS account you are signed in to:

   ```bash
   aws sts get-caller-identity
   ```

4. Follow the guide, and review the output of `terraform plan` before you apply it.
5. When you finish, follow the project's cleanup steps so that resources do not keep costing money.

If you are new to AWS, set up [cost alerts](explore-aws/budgets/README.md) first, then try the [Explore AWS labs](explore-aws/README.md).

> [!IMPORTANT]
> These projects create billable AWS resources. Several stacks, including TiDB, Airbyte, Airflow, Dremio, Glue, and Metabase, are documented as tested locally or not yet deployed to AWS. Read the status notes in each guide, and review the code before using it in production.

## FAQ

### Do the EC2 labs stop automatically?

The Kubernetes and GPU labs power off four hours after boot. TiDB, Airbyte, Airflow, and Dremio run in timed sessions that EventBridge Scheduler and SSM Automation end. A stopped instance still incurs EBS storage charges.

### Can I deploy one project without the others?

Yes, with two exceptions: `data-platform-network` connects stacks that you have already deployed, and `glue` needs a TiDB endpoint to load data into. Some projects also have optional integrations, such as Airflow triggering Airbyte.

### Which AWS regions do the projects use?

Most default to Tokyo (`ap-northeast-1`). The AI platform and the Kubernetes lab use Sydney (`ap-southeast-2`). Check the region in the project's variables before you deploy.

## Adding a project

Put new infrastructure in its own directory with a README, then add it to the matching table above.
