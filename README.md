# AWS Deploy Platform

A small web app hosted on AWS the way a real team would host it. Everything is written as Terraform code, so the whole platform can be built with one command and removed with another. A GitHub Actions pipeline deploys new versions of the app without any AWS keys stored anywhere.

**Stack:** Terraform, AWS (VPC, ALB, ECS Fargate, ECR, RDS MySQL, Secrets Manager, IAM, S3), GitHub Actions with OIDC, FastAPI, Podman or Docker.

## What it does

1. A visitor sends a request to the Application Load Balancer.
2. The load balancer forwards it to a FastAPI container running on ECS Fargate.
3. The app can query a MySQL database that lives in private subnets and has no public address.
4. The database password is generated and stored by AWS, and is handed to the container only when it starts.
5. When code under `app/` changes on `main`, GitHub Actions builds the image, pushes it to ECR, and rolls it out to ECS.

## Architecture

```mermaid
flowchart TD
    User([Browser or curl]) ==>|HTTP port 80| ALB[Application Load Balancer, 2 public subnets in 2 AZs]
    ALB ==>|port 8000, health check on /health| ECS[ECS Fargate service, FastAPI container]
    ECS ==>|MySQL port 3306| RDS[(RDS MySQL 8.4, private subnets)]
    SM[Secrets Manager, DB password] ==>|injected at container start| ECS
    ECR[(ECR, images tagged with commit ID)] ==>|image pull| ECS
    GH[GitHub Actions] ==>|OIDC, temporary credentials| ROLE[IAM role github-actions-deploy]
    GH ==>|push image| ECR
    GH ==>|new task definition and service update| ECS
```

Network layout in `ap-south-1`:

| Part | Detail |
|-|-|
| VPC | 10.0.0.0/16 |
| Public subnets | 10.0.0.0/24 and 10.0.1.0/24, in two availability zones, routed to an internet gateway |
| Private subnets | 10.0.10.0/24 and 10.0.11.0/24, in two availability zones, no route to the internet |
| ALB | Listens on port 80, forwards to a target group on port 8000, health check on `/health` |
| ECS | Fargate service with one task (0.25 vCPU, 0.5 GB), logs sent to CloudWatch |
| RDS | MySQL 8.4 on db.t3.micro, not publicly accessible, accepts port 3306 only from the app security group |

## Repository layout

```
.
├── app/                     FastAPI app and Containerfile
├── infra/
│   ├── bootstrap/           S3 bucket that stores Terraform state
│   ├── global/              GitHub OIDC provider and the deploy role
│   ├── modules/vpc/         Reusable network module
│   └── envs/dev/            ALB, ECS, ECR, RDS, secrets for the dev environment
├── .github/workflows/       deploy-app.yml, the CI/CD pipeline
└── docs/                    Screenshots and notes
```

The app has three endpoints:

| Endpoint | Purpose |
|-|-|
| `/` | Returns a status message |
| `/health` | Used by the load balancer. It never touches the database, so a database problem cannot make the load balancer kill healthy containers |
| `/db-check` | Connects to MySQL and returns the server version |

## Design decisions

**Remote state in S3.** Terraform state lives in a versioned, encrypted bucket with public access blocked, and S3 native locking stops two runs from changing state at once. The bucket name is kept out of Git for the dev environment by passing it in at `terraform init`.

**No NAT gateway in dev.** A NAT gateway costs money every hour it exists. Dev tasks run in public subnets with a public IP so they can pull their image, and a security group allows traffic only from the load balancer. Visitors cannot reach a container directly. A production setup would use private subnets with a NAT gateway or VPC endpoints.

**Database password never touches the code.** RDS generates the master password and stores it in Secrets Manager. ECS reads one field of that secret at container start and passes it in as an environment variable. Besides the standard ECS execution permissions, the task execution role may read only that one secret.

**MySQL 8.4 instead of 8.0.** RDS for MySQL 8.0 passed the end of standard support in July 2026, and new instances on 8.0 are charged for Extended Support per vCPU per hour. Choosing 8.4 avoids that.

**Images tagged with the commit ID.** Every deploy uses a unique tag, so the running version can always be traced to an exact commit. The tag `latest` is never used.

**Pipeline owns the running version, Terraform owns the infrastructure.** The ECS service ignores changes to its task definition (`ignore_changes`), so Terraform does not undo what the pipeline deploys.

## CI/CD with GitHub OIDC

Storing AWS access keys in GitHub would mean long-lived credentials that stay valid if they leak. This project uses OpenID Connect instead.

1. On every run, GitHub gives the job a signed identity token.
2. AWS checks the token against the role's trust policy, which accepts only this repository on the `main` branch.
3. If the check passes, AWS returns temporary credentials that expire on their own.

The role can push to one ECR repository, update one ECS service, register task definitions, and pass one execution role. It can do nothing else.

Pipeline steps in `deploy-app.yml`:

1. Check out the code.
2. Get temporary AWS credentials through OIDC.
3. Log in to ECR.
4. Build the image and push it, tagged with the commit ID.
5. Download the current task definition and swap in the new image.
6. Deploy to ECS and wait until the service is stable.

Measured on a real run: a push reached a healthy deployment in about 6 minutes. OIDC login took 2 seconds, build and push took 16 seconds, and the rest was ECS waiting for the new task to pass health checks before stopping the old one.

## Deploy it yourself

**Requirements:** an AWS account, Terraform 1.10 or newer, AWS CLI v2, Podman or Docker, and a GitHub repository of your own.

**1. Create the state bucket.**
```
cd infra/bootstrap
terraform init
terraform apply
```
Note the bucket name in the output.

**2. Point the dev environment at it.** Copy `infra/envs/dev/backend.hcl.example` to `infra/envs/dev/backend.hcl` (the real file is ignored by Git) and put your bucket name in it:
```
bucket = "your-state-bucket-name"
```
```
cd infra/envs/dev
terraform init -backend-config=backend.hcl
```

**3. Create the OIDC role.** First change the `bucket` line in the backend block of `infra/global/main.tf` to your own state bucket. Then, in `infra/global/github_oidc.tf`, set the trust policy subject to match your repository. GitHub may include numeric account and repository IDs in the token subject, so print the token claims in a test workflow step and copy the exact value. Then:
```
cd infra/global
terraform init
terraform apply
terraform output deploy_role_arn
```
Save the role ARN as a repository secret named `AWS_ROLE_ARN` under Settings, Secrets and variables, Actions.

**4. Create the ECR repository and push a starting image.**
```
cd infra/envs/dev
terraform apply -target=aws_ecr_repository.app
REPO=$(terraform output -raw ecr_repo_url)
aws ecr get-login-password --region ap-south-1 | podman login --username AWS --password-stdin "${REPO%%/*}"
cd ../../../app
podman build -f Containerfile -t demo-app:v2 .
podman tag demo-app:v2 "$REPO:v2"
podman push "$REPO:v2"
```

**5. Build everything else.** RDS takes around 10 minutes.
```
cd ../infra/envs/dev
terraform apply
curl http://$(terraform output -raw alb_dns_name)/health
curl http://$(terraform output -raw alb_dns_name)/db-check
```

**6. Try the pipeline.** Change the message in `app/main.py`, commit, and push to `main`. Watch the Actions tab, then check that the running image tag matches your commit ID:
```
aws ecs describe-task-definition --task-definition dev-demo-app --query 'taskDefinition.containerDefinitions[0].image' --output text
git rev-parse HEAD
```

**7. Tear it down.**
```
cd infra/envs/dev
terraform destroy
```
Leave `infra/bootstrap` and `infra/global` in place. They cost almost nothing and are needed for the next run.

## Cost

The dev stack is destroyed after every session. While it is running, the load balancer, the Fargate task, the public IPv4 addresses, and the RDS instance each bill by the hour, which adds up to roughly a couple of dollars a day by my estimate. Check current AWS pricing for your region. AWS Budgets alerts are set as a safety net.

## Screenshots

Pipeline run, all steps green:

<img width="1200" height="750" alt="f0262347-ad16-483c-8ebf-a1eea282b85a" src="https://github.com/user-attachments/assets/8475f859-2693-4544-994f-6df650627318" />


App answering through the load balancer:

<img width="1200" height="750" alt="3146b757-75c3-493d-a7cf-4378ddd9d9e4" src="https://github.com/user-attachments/assets/318383e7-6fe3-4516-afcb-b1806c80811b" />


ECS service with a running task:

<img width="1200" height="750" alt="831897e9-ec9c-43ba-9661-0576fab60e22" src="https://github.com/user-attachments/assets/10e46210-640a-4ce1-a8c4-d4cca420a1d2" />

Load balancer target group with a healthy target:

<img width="949" height="720" alt="93f125d1-0055-4381-873d-4957962758ff" src="https://github.com/user-attachments/assets/488c8576-901a-4009-b03b-90dca5b47366" />


App connected to the private database:

<img width="943" height="47" alt="51d8e0f7-9edb-48c4-b01f-0969079e407a" src="https://github.com/user-attachments/assets/670ab7dd-1ff3-4347-92d1-9d8a2fb93a31" />


## Problems I ran into

A short log of real failures and how I diagnosed them.

| Symptom | Cause | Fix |
|-|-|-|
| `terraform plan` said "No changes" and ignored my module | Files were saved in the wrong folders and one was empty | Fixed the folder layout, ran Terraform from `envs/dev`, and listed all `.tf` files with `find` |
| `InvalidSubnet.Conflict` on apply | The private subnet reused the public subnet's CIDR range. A plan cannot catch overlaps, only AWS can | Gave it its own range and re-ran apply. Terraform kept the resources that had succeeded |
| New `/db-check` route returned 404 right after apply | The old task was still serving traffic until the new one passed its health check | Checked the service's deployment state until the rollout completed |
| Pipeline: "Could not load credentials from any providers" | The role ARN never reached the action, so `role-to-assume` was empty. The action's logged inputs had no `role-to-assume` line | Stored the ARN as a repository secret |
| Pipeline: "Not authorized to perform sts:AssumeRoleWithWebIdentity" | The trust policy looked fine, but the token subject GitHub sent contained numeric IDs, so the exact match failed | Printed the token claims in a debug step, then updated the trust policy to the exact subject |
| `docker push` failed with `403 Forbidden` on a manifest HEAD request | The CI role could write images but not read them, and a push checks for existing layers first | Added `ecr:BatchGetImage` and `ecr:GetDownloadUrlForLayer`, scoped to the one repository |

## Known limitations

* Only a dev environment exists. A prod environment with its own variables is not built yet.
* The ALB serves plain HTTP. There is no domain or TLS certificate yet.
* Dev settings are used for the database: single AZ, no backups, and no final snapshot on destroy.
* Dependencies in `requirements.txt` are not pinned to versions yet.
* There are no CloudWatch alarms and no automatic rollback on a failed deploy yet.
* Terraform changes are applied by hand. A pipeline that runs `terraform plan` on pull requests is not built yet.

## Roadmap

1. CloudWatch alarms for CPU, 5xx errors and unhealthy targets, with SNS email alerts.
2. ECS deployment circuit breaker with automatic rollback, tested by deploying a broken image on purpose.
3. A read-only role and workflow that posts `terraform plan` on pull requests.
4. A prod environment built from the same modules.
5. HTTPS with ACM and a custom domain.
