# aws-supply-chain-security

A pipeline that builds a container image, lists what is inside it, scans it for known flaws, pushes it to Amazon ECR and signs it without a stored key. The signature is checked in the same run. A second scan inside AWS can send an alert.

[![The pipeline in eight steps, with the checks that end a run and the two recorded runs](https://cdn.jsdelivr.net/gh/JadenRazo/aws-supply-chain-security@e227dd9433795b401ba93247fde547cb6ac1af78/docs/diagrams/pipeline.png)](docs/diagrams/pipeline.svg)

## At a glance

- **The scan comes before the push.** In the default mode, a high or critical flaw that already has a fix ends the run, and nothing reaches the registry.
- **No key to steal.** AWS access and signing both start from a short-lived GitHub token.
- **Exact inputs.** Only a full commit ID of the source app is accepted, and the image tag is made from it.
- **Checked by hand too.** `cosign verify` was repeated outside the workflow and passed.
- **Status: recorded in May 2026.** The evidence is historical. Nothing here says that the AWS part still runs.

## Architecture

[![GitHub, Sigstore and two AWS accounts, from the source commit to the alert email](https://cdn.jsdelivr.net/gh/JadenRazo/aws-supply-chain-security@e227dd9433795b401ba93247fde547cb6ac1af78/docs/diagrams/architecture.png)](docs/diagrams/architecture.svg)

| Part | Job |
| --- | --- |
| [`supply-chain.yml`](.github/workflows/supply-chain.yml) | Runs all pipeline steps. Started by hand only |
| [`sre-reference-app`](https://github.com/JadenRazo/sre-reference-app) | The app that is built, a small Python web service |
| syft and grype | List the contents (SBOM) and look for known flaws |
| cosign with Sigstore | Signs the image digest. Fulcio issues the certificate, Rekor keeps the public record |
| Amazon ECR | Stores the image and its signature. Tags cannot be overwritten, and every pushed image is scanned |
| EventBridge, Lambda, SNS | Turn a finished ECR scan into an email if it has high or critical findings |
| Terraform in [`infra/`](infra/) | Creates the registry and the alert path in a workload account |

The sign-in roles and the account list come from [`sre-landing-zone`](https://github.com/JadenRazo/sre-landing-zone). The workflow enters through a role in the management account and then switches to the workload account.

## How the pipeline works

1. **Pick a commit.** The input must be a full 40-character commit ID. A branch name is refused, because a branch can move.
2. **Build.** The image is built on the runner and stays there.
3. **List the contents.** syft writes an SBOM in SPDX format. It is kept as a workflow artifact for 30 days.
4. **Scan.** grype looks for high and critical flaws. The report goes to GitHub code scanning in both modes.
5. **Push.** Only now does the image go to ECR.
6. **Sign.** cosign signs the exact digest, not the tag.
7. **Verify.** The run fails unless the signature comes from this workflow file and the token came from GitHub Actions.

The `mode` input decides what a found flaw does:

| Mode | A high or critical flaw with a fix |
| --- | --- |
| `gate` (default) | Ends the run before the push |
| `demo` | Is reported, and the run goes on to push, sign and verify |

Flaws without a fix do not end a run in either mode. The mode is written into the summary of every run.

## What the signature proves

[![How the image is signed, the four questions a verifier asks, and what a valid signature does not say](https://cdn.jsdelivr.net/gh/JadenRazo/aws-supply-chain-security@e227dd9433795b401ba93247fde547cb6ac1af78/docs/diagrams/signing.png)](docs/diagrams/signing.svg)

A valid signature ties one exact image to one workflow in this repository. It does not say that the image is free of flaws or ready to deploy. [Read more about signing without a key](docs/cosign-keyless-signing.md).

## Recorded results

All runs below are from 7 May 2026, unless another date is given.

| What was tested | Result | Evidence |
| --- | --- | --- |
| Gate mode | [Run 5](https://github.com/JadenRazo/aws-supply-chain-security/actions/runs/25510475303) stopped at the scan. Nothing was pushed | Run page |
| Demo mode, same commit | [Run 6](https://github.com/JadenRazo/aws-supply-chain-security/actions/runs/25510476280) reported the flaw, then pushed, signed and verified. The job took 1 min 35 s | [Screenshot](screenshots/01-workflow-success.png) |
| Signature checked outside the workflow | `cosign verify` passed for the pushed digest | [Output](screenshots/02-cosign-verify-cli.txt), [signature in ECR](screenshots/02b-cosign-tree.txt) |
| Contents list | 105 package entries | [Excerpt](screenshots/05-syft-sbom-excerpt.txt) |
| ECR scan of the same image | Complete, no findings. The two scanners did not agree | [Output](screenshots/03-ecr-scan-cli.txt) |
| Alert path, 8 May 2026 | A made-up event with 2 critical and 5 high findings made the Lambda function publish to SNS. The email itself was not recorded | [Log](screenshots/04-lambda-log.txt) |

## Problems solved

- **The scanner could not scan.** Runs 1 and 2 failed because the pinned grype version brought an outdated flaw database. The runs stopped, but for the wrong reason ([screenshot of run 2](screenshots/01b-workflow-gate-fail.png)). A newer scan action [fixed it](https://github.com/JadenRazo/aws-supply-chain-security/commit/45eefd896708b6fa1781cacf81bec148d0ac7ca5), and from run 3 on the scan stopped on real findings.
- **Flaws nobody can fix yet.** They blocked every build without giving anyone something to do. The gate now counts only flaws that have a fix.
- **Pull requests needed AWS.** Every pull request was red once the AWS role was gone. Checks now run without any AWS access. [Read the review](docs/ci-failure-review-2026-08.md).

## Run it yourself

Check the code without AWS:

```sh
python -m unittest discover -s infra/lambda/tests -v
terraform -chdir=infra fmt -check -recursive
terraform -chdir=infra init -backend=false -input=false
terraform -chdir=infra validate
```

To run the pipeline you need your own AWS accounts and sign-in roles:

1. Set your email address and state bucket, then apply the stack as described in [infra/README.md](infra/README.md).
2. Set the repository variables `AWS_ROLE_ARN`, `AWS_REGION` and `ECR_REPOSITORY`, and the secret `WORKLOADS_DEV_ACCOUNT_ID`.
3. Start `supply-chain.yml` by hand with a full commit ID of the source app.
4. Check the result:

```bash
# 1. The image and its signature are in ECR
aws ecr describe-images --repository-name supply-chain-demo \
  --profile workloads_dev --region us-west-2

# 2. Find the address and the digest. The tag is the start of the commit ID
SOURCE_SHA=<full commit ID of the source app>
ECR_URI=$(aws ecr describe-repositories --repository-names supply-chain-demo \
  --profile workloads_dev --region us-west-2 \
  --query 'repositories[0].repositoryUri' --output text)
DIGEST=$(aws ecr describe-images --repository-name supply-chain-demo \
  --image-ids imageTag="${SOURCE_SHA:0:12}" \
  --profile workloads_dev --region us-west-2 \
  --query 'imageDetails[0].imageDigest' --output text)

# 3. Check the signature (use your own repository name here)
cosign verify "${ECR_URI}@${DIGEST}" \
  --certificate-identity-regexp "https://github.com/JadenRazo/aws-supply-chain-security/\.github/workflows/supply-chain\.yml@.*" \
  --certificate-oidc-issuer "https://token.actions.githubusercontent.com"

# 4. Show what is attached to the image
cosign tree "${ECR_URI}@${DIGEST}"
```

`cosign verify` ends with an error if the signature is missing or comes from another workflow.

**Cost.** The design estimate is near $0 per month at low volume. Image storage, Lambda runs, SNS messages and logs kept for 7 days can cost money. This is an estimate, not a bill.

## Known limits

- **Nothing is deployed from here.** A job that uses the image would have to run the same `cosign verify` first.
- **The signature is checked after the push.** If signing fails, an unsigned image can stay in ECR.
- **Any branch of this repository can sign.** The check looks at the workflow file, not at the branch.
- **The run that finished used demo mode.** No gate run has passed the scan yet, and refusing a wrong signature has not been recorded.
- **The contents list is not signed** and is deleted after 30 days.
- **The shared Terraform state has not run against real AWS.** `apply.yml` now keeps its state in S3. That was tested with a local AWS simulator, because the accounts of this lab are deleted.
- **Pushed images are scanned once.** Flaws found later raise no alert.

[What I would do differently in production](docs/what-id-do-differently.md) explains most of these.

## More to read

- [Contents list and flaw scan: why both](docs/sbom-vs-vuln-scan.md)
- [Signing without a key](docs/cosign-keyless-signing.md)
- [Review of the failing checks, August 2026](docs/ci-failure-review-2026-08.md)
- [Terraform stack](infra/README.md)
- [Report a security problem](SECURITY.md)

## Repository layout

| Folder | Contents |
| --- | --- |
| [`.github/workflows/`](.github/workflows/) | Checks for pull requests, the pipeline, and the manual Terraform run |
| [`infra/`](infra/) | Terraform for ECR, EventBridge, Lambda and SNS, with the Lambda code and its tests |
| [`docs/`](docs/) | Background, reviews and pictures |
| [`screenshots/`](screenshots/) | Recorded runs and command output. Account numbers are covered or replaced by examples |

[MIT License](LICENSE)
