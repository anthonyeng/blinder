# Blinder on AWS

The "fully managed, scalable" deployment: everything Blinder runs locally with `make up`, on
managed AWS services, described as code (OpenTofu, compatible with Terraform) and deployed with a
handful of `make aws-*` commands. Nothing here costs anything until `make aws-apply`.

## Architecture

```mermaid
flowchart LR
  phone["iPhone app"]
  browser["Dashboard in a browser"]

  subgraph edge["AWS edge"]
    cf["CloudFront<br/>https://xxxx.cloudfront.net<br/>(free name, real certificate)"]
  end

  subgraph vpc["VPC 10.40.0.0/16, Frankfurt, 2 availability zones"]
    subgraph public["Public subnets"]
      lk["LiveKit host (EC2, self-healing group of 1)<br/>wss://live.&lt;ip&gt;.sslip.io<br/>Caddy HTTPS + WebRTC 7881/tcp 7882/udp"]
      nat["NAT gateway"]
    end
    subgraph private["Private subnets (nothing reachable from the internet)"]
      alb["Internal load balancer"]
      subgraph ecs["ECS Fargate"]
        api["api x2-6"]
        dash["dashboard"]
        ingest["ingest x1"]
        workers["workers: OCR, objects, embed<br/>(Fargate Spot)"]
        cleanup["cleanup (10-minute retention)"]
        qdrant["qdrant<br/>qdrant.blinder.local"]
      end
      rds[("RDS PostgreSQL 17<br/>Multi-AZ, encrypted")]
      msk[("Amazon MSK (Kafka)<br/>2 brokers, TLS")]
    end
  end

  s3[("S3: frame images<br/>private, 1-day expiry")]
  sm["Secrets Manager"]
  ecr["ECR + CodeBuild"]
  ext["Anthropic, ElevenLabs,<br/>Apple sign-in keys"]

  phone -- "HTTPS: sign in, ask, config" --> cf
  browser -- HTTPS --> cf
  cf -- "VPC origin (private)" --> alb
  alb -- "/api/*" --> api
  alb -- "/*" --> dash
  phone -- "live video (WebRTC)" --> lk
  browser -- "live video" --> lk
  ingest -- "subscribes (via NAT)" --> lk
  ingest --> s3
  ingest -- frames.kept --> msk
  msk --> workers
  workers --> s3
  workers --> rds
  workers --> qdrant
  api --> rds
  api --> qdrant
  api --> s3
  api -- "Claude, voice (via NAT)" --> nat --> ext
  cleanup --> rds
  cleanup --> qdrant
  cleanup --> s3
  sm -. "keys at task start" .-> ecs
  ecr -. images .-> ecs
```

| Piece | AWS service | Why this way |
|---|---|---|
| Front door | **CloudFront** with the default `*.cloudfront.net` certificate | A real HTTPS name for free (the iPhone refuses plain HTTP off the home Wi-Fi). Dashboard and API share one origin: first-party login cookie, no CORS. |
| Load balancer | **Internal ALB**, reached through a **CloudFront VPC origin** | The load balancer has no public address at all; only CloudFront can reach it. `/metrics` is never served. |
| API, dashboard, ingest, workers, cleanup | **ECS on Fargate** (x86_64; PaddleOCR has no Linux ARM build) | No servers to patch. The API autoscales 2-6 tasks on CPU, OCR and embedding workers 1-3. Workers and cleanup run on **Fargate Spot** (~70% cheaper; a reclaimed task restarts and its Kafka consumer group continues). Ingest, cleanup and Qdrant run exactly once (a deploy stops the old task first). |
| Database | **RDS PostgreSQL 17**, Multi-AZ, encrypted, private | Managed backups, failover and minor upgrades. RDS generates the password and keeps it in its own Secrets Manager secret; it is never in OpenTofu state. `unaccent` and `pg_trgm` are available on RDS. |
| Messages | **Amazon MSK** (Kafka), 2 brokers, TLS | The same Kafka API as Redpanda locally; the app creates its topics. Only the tasks' security group can reach the brokers. |
| Frame images | **S3**, private, encrypted, unversioned, objects expire after 1 day | A delete is a real delete; the 1-day expiry is a safety net behind the app's 10-minute job (hard rule 5). Tasks use their IAM role, no stored keys. |
| Vector search | **Qdrant on ECS** (Service Connect name `qdrant.blinder.local`) | Its data lives 10 minutes by design, so an ephemeral container is enough: no extra vendor account, no persistent disk. |
| Live video | **LiveKit on EC2** (Auto Scaling Group of 1) with an Elastic IP | Camera video never leaves the AWS account. The instance attaches the fixed IP to itself at boot, so its free name `live.<ip>.sslip.io` (with a Let's Encrypt certificate via Caddy) never changes. |
| Images | **ECR**, built by **CodeBuild** from the committed code | Built on x86_64 in the cloud (no emulation on the Mac); model weights baked into the image, so tasks start without downloading anything. |
| Secrets | **Secrets Manager** | `blinder/app` (AI keys, dashboard password, session and LiveKit secrets) for the tasks, `blinder/livekit` (only the LiveKit keys) for the LiveKit host, and the RDS secret. Written by `scripts/aws/secrets.sh`; values never in git or state (hard rule 8). |
| Watching | **CloudWatch** logs (14 days) and alarms, **SNS** email, **AWS Budgets** | Alarms for server errors, services with no running task, database CPU and disk, and the LiveKit host; a monthly budget alert. |

### Security and privacy

- Only CloudFront (HTTPS) and the LiveKit host (HTTPS + WebRTC ports) are reachable from the
  internet. ECS tasks, the load balancer, the database and Kafka sit in private subnets.
- **No SSH anywhere:** debugging is `aws ecs execute-command` for containers and Systems
  Manager Session Manager for the LiveKit host. IMDSv2 is required on the host.
- **Least privilege:** each service has its own task role (the API may read/write/delete
  frames, ingest may write, workers only read, cleanup only delete). The LiveKit host can read
  only the LiveKit keys and attach only its own Elastic IP.
- **Encryption:** TLS from phone to CloudFront, to LiveKit, to Kafka, to PostgreSQL
  (`rds.force_ssl`), and to S3 (bucket policies deny plain HTTP); encrypted disks everywhere.
- **Backups and the 10-minute rule:** RDS keeps 1 day of automated backups by default
  (`db_backup_retention_days`). Those backups can hold up to a day of frame *rows* (OCR text and
  object lists, never images, which are only in S3). Set it to 0 for the strict reading of rule 5,
  at the cost of losing accounts if the database is lost. Deleting the database also deletes its
  automated backups.

## What it costs

On-demand prices in Frankfurt, estimated (October 2026), with the defaults. Your real bill also
depends on traffic and on the Fargate Spot discount; the Anthropic and ElevenLabs bills are separate.

| Part | Sized as | ≈ $/month |
|---|---|---|
| ECS Fargate | api 2 × (1 vCPU, 4 GB), dashboard (0.5, 1), ingest (1, 2), Qdrant (0.5, 1) | 181 |
| ECS Fargate Spot | OCR (2, 4), embedding (2, 4), objects (1, 2), cleanup (0.5, 1) | 70 (up to ~115 if Spot is less discounted) |
| Fargate extra disk | +10 GB per server task (the image with models is large) | 6 |
| RDS PostgreSQL | db.t4g.small, Multi-AZ, 20 GB gp3 | 60 |
| Amazon MSK | 2 × kafka.t3.small, 10 GB each | 79 |
| LiveKit host | EC2 t3.medium, 20 GB disk | 37 |
| NAT gateway | 1 gateway and a little traffic | 40 |
| Load balancer | internal ALB | 25 |
| Public IPv4 | NAT and LiveKit addresses | 7 |
| CloudFront | the first 1 TB out each month is free | 0-2 |
| CloudWatch | logs, Container Insights, 12 alarms | 15 |
| ECR, S3, Secrets Manager, CodeBuild | images, 3 secrets, ~10 builds | 10 |
| **Total while running** | | **≈ $530** |
| **Paused** (`make aws-stop`) | MSK, NAT, load balancer, IPs and storage keep billing | **≈ $155** |

Cheaper while developing: `db_multi_az = false` (about -$30). More resilient:
`single_nat_gateway = false` (about +$40), `enable_waf = true` (about +$6). See
`terraform.tfvars.example`. `make aws-destroy` stops all charges.

## Runbook

### Once: AWS access

1. An AWS account, and an IAM user (or Identity Center user) allowed to create these services
   (AdministratorAccess is simplest for the first deploy).
2. On this Mac: `aws configure --profile blinder` — paste the access key **in your own
   terminal**, never into a chat. Region: `eu-central-1`.
   (The scripts use `AWS_PROFILE=blinder` and `AWS_REGION=eu-central-1` unless you set others.)
3. Optional: `cp infra/aws/terraform.tfvars.example infra/aws/terraform.tfvars` and set
   `alert_email`.

### First deploy (about an hour, mostly waiting)

```bash
make aws-bootstrap   # the S3 bucket for OpenTofu state; writes infra/aws/backend.hcl (starts "paused")
make aws-plan        # see what will be created (about 125 resources)
make aws-apply       # creates everything; containers stay at 0 (30-40 min: MSK and RDS are slow)
make aws-secrets     # API keys from .env + generated secrets -> Secrets Manager (never printed)
make aws-build       # CodeBuild builds both images from the committed code (15-25 min)
make aws-deploy      # runs that build, starts everything, prints the app URL
```

Then on the iPhone: Settings → Advanced → Server address = the app URL, and sign in again.
The dashboard is at the same URL (password: `make aws-secrets` prints how to read it).

### Every update

```bash
git commit ...       # only committed code ships (make aws-build DIRTY=1 to override)
make aws-build && make aws-deploy
```

`make aws-deploy TAG=<sha>` rolls back to an earlier build (ECR keeps the last 10).
Changed keys in `.env`? `make aws-secrets && make aws-deploy` (tasks read secrets when they start).

### Between demos

```bash
make aws-stop        # services to 0, LiveKit host off, database stopped (~$155/month remains)
make aws-start       # back in a few minutes
```

AWS starts a stopped database again by itself after 7 days; run `make aws-stop` again then.

### Looking inside

| Want to | Do |
|---|---|
| Logs | CloudWatch Logs: `/blinder/api`, `/blinder/ingest`, `/blinder/worker-ocr`, ... (`aws logs tail /blinder/api --follow`) |
| A shell in a container | `aws ecs execute-command --cluster blinder --task <task id> --container api --interactive --command /bin/sh` |
| The LiveKit host | Systems Manager → Session Manager → the `blinder-livekit` instance; setup log in `/var/log/blinder-livekit-setup.log` |
| Health | `curl https://<app url>/readyz` |
| All names and URLs | `make aws-outputs` |

### Tear down

`make aws-destroy` asks you to type the region, optionally keeps a final database snapshot, and
deletes everything except the state bucket (it prints how to remove that too).

## Tests (no AWS needed)

```bash
cd infra/aws && tofu init -backend=false && tofu validate && tofu test
```

`tests/stack.tftest.hcl` runs the whole stack against mock providers and checks the design rules:
internal load balancer, keys only from Secrets Manager, one ingest and one Qdrant at a time,
1-day image expiry, private encrypted database, IMDSv2, the LiveKit name, and the paused and
high-availability variants.

## Settings the server reads

The ECS tasks get these (see `ecs.tf`); `blinder/config.py` builds the database URL from the
`DB_*` parts and uses the task role for S3 when `S3_CREDENTIALS=iam`:
`DB_HOST DB_PORT DB_NAME DB_USER DB_PASSWORD DB_SSL QDRANT_URL S3_CREDENTIALS S3_ENDPOINT S3_REGION
S3_BUCKET KAFKA_BOOTSTRAP KAFKA_SECURITY_PROTOCOL KAFKA_REPLICATION_FACTOR LIVEKIT_URL
LIVEKIT_PUBLIC_URL APPLE_AUDIENCE COOKIE_SECURE DASHBOARD_ORIGINS PUBLIC_HOST HF_HUB_OFFLINE
TRANSFORMERS_OFFLINE PADDLE_PDX_DISABLE_MODEL_SOURCE_CHECK BLINDER_MODELS_DIR HF_HOME
YOLO_CONFIG_DIR PADDLE_PDX_CACHE_HOME`, plus the secrets `ANTHROPIC_API_KEY ELEVENLABS_API_KEY
DASHBOARD_PASSWORD SESSION_SECRET LIVEKIT_API_KEY LIVEKIT_API_SECRET`.

## Known limits and next steps

- **Qdrant restarts empty.** That loses at most 10 minutes of search-by-meaning (text search still
  works); the embedding worker must recreate the collection if it disappears.
- **One LiveKit host.** It replaces itself if it fails (a minute or two without live video). More
  phones than one t3.medium can carry: a bigger instance, or LiveKit's multi-node setup with Redis.
  There is no TURN server yet, so phones on networks that block UDP *and* TCP 7881 cannot stream.
- **Let's Encrypt limits:** about 5 new certificates per week for the same LiveKit name. Normal
  replacements are fine; dozens of instance refreshes in a week are not.
- **Fargate Spot** can reclaim a worker with 2 minutes' notice; frames queue in Kafka meanwhile.
  `workers_on_spot = false` if that matters. ECS does not fall back to regular Fargate by itself.
- Hardening when this becomes a product: MSK IAM authentication, a custom domain with an ACM
  certificate (then HTTPS from CloudFront to the load balancer too), WAF managed rule sets,
  GPU workers on ECS with EC2 capacity providers, and an ADOT collector for traces in X-Ray.
