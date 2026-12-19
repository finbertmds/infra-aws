# AWS cost guardrails

Run the commands in this guide from the `explore-aws/budgets/` directory (`cd explore-aws/budgets` from the repository root).

This standalone Terraform stack manages one account-wide AWS Budgets cost budget, `monthly-cost-guardrail`. Its USD 20 monthly threshold measures costs before credits and refunds. AWS sends email alerts when actual cost exceeds USD 5, 10, 15, and 20, and when forecasted cost exceeds USD 20. AWS Budgets monitoring and notifications have an estimated incremental charge of USD 0 per month. The stack uses the alert-only budget and has no workload deployment or Render integration. [AWS Budgets pricing](https://aws.amazon.com/aws-cost-management/aws-budgets/pricing/) · [Terraform budget resource schema](https://registry.terraform.io/providers/hashicorp/aws/6.46.0/docs/resources/budgets_budget)

The deployment script uses one AWS CLI profile for STS, account plan checks, and Terraform. It gets the target account from STS and verifies the account and principal again after approval. Before planning and before applying, it uses `GetAccountPlanState` in `ap-northeast-1` to identify the account plan. A Free plan requires active status and at least USD 20 in remaining credits. A Paid plan skips the credit check. An AWS CLI failure or unverifiable response stops the run. [Free Tier API](https://docs.aws.amazon.com/aws-cost-management/latest/APIReference/API_freetier_GetAccountPlanState.html) · [STS GetCallerIdentity](https://docs.aws.amazon.com/STS/latest/APIReference/API_GetCallerIdentity.html)

## IAM setup

Use an existing profile with temporary AWS credentials, such as a profile authenticated with `aws login` or IAM Identity Center. The profile needs permission to read the Free Tier plan and to read and modify `monthly-cost-guardrail`. If it already has those permissions, continue to deployment.

To grant these permissions, have the account administrator replace `ACCOUNT_ID` in [`iam/apply.json`](iam/apply.json) and attach the policy to the principal used by the profile. If you already use `guardrail-apply`, update its existing policy with this version and use that profile for the whole deployment. The template explicitly denies Free Tier upgrades and AWS Organizations and Control Tower actions. [Free Tier IAM actions](https://docs.aws.amazon.com/service-authorization/latest/reference/list_freetier.html) · [Budgets IAM actions](https://docs.aws.amazon.com/service-authorization/latest/reference/list_budgets.html)

## Manual deployment

1. Install Python 3.9+, Terraform 1.14+, and AWS CLI v2 with `aws freetier get-account-plan-state` and `aws configure export-credentials`. Sign in with the profile you intend to use.
2. From this directory, copy the alert email template, replace the address, and initialize the provider. `init` uses local state and may download the pinned AWS provider from the Terraform Registry. Retain the generated `terraform/.terraform.lock.hcl` for version control.

   ```sh
   umask 077
   cp terraform/budget.auto.tfvars.example terraform/budget.auto.tfvars
   ${EDITOR:-vi} terraform/budget.auto.tfvars
   terraform -chdir=terraform init -input=false
   ```

3. Run the wrapper from an interactive terminal. It uses the AWS CLI profile named `default`. Add `--profile my-profile` to select another profile or `--account-id 123456789012` to require a specific account.

   ```sh
   python3 scripts/deploy.py
   ```

4. Review the displayed saved plan and its incremental charge estimate. Check the account, budget amount, alert thresholds and recipient. To authorize AWS changes for that run, type `APPLY <12-character digest>` exactly as displayed. Any other response cancels. The wrapper verifies the apply identity, rechecks the account plan and any required credits, verifies the saved plan again, and applies that same file. A no-change plan exits without applying. A failed apply can leave partial changes. Check the result and rerun the wrapper for a fresh review before retrying.
5. **Verify the alert email after deployment.** A new recipient must confirm their address before AWS Budgets sends them alerts. [AWS Budgets email verification](https://docs.aws.amazon.com/cost-management/latest/userguide/budgets-email-recipients.html)

   1. In the AWS Console, go to **Billing and Cost Management → Budgets**, open `monthly-cost-guardrail`, and scroll to **Email verification**.
   2. If the address still needs verification, use the send or resend option in the **Action** column. To send to multiple recipients, select their rows and choose **Send verifications**.
   3. Open the verification email, follow its link, and sign in to the same AWS account to confirm the address. If the message is missing, check spam or resend it from the budget details page.
   4. Refresh the budget details and check that the recipient shows **Verified** (called **Active** in the AWS guide) and is listed for all **5 alerts**.

6. To deploy to another AWS account, sign in to that account and run the wrapper again. The wrapper uses `.guardrail-state/<account-id>.tfstate` for each account. If you have an existing `terraform/terraform.tfstate` from an older deployment, the wrapper uses it only for the account recorded in that file. Keep state and backups for future updates. Terraform can reuse the installed provider in `terraform/.terraform/`.

The wrapper uses the AWS CLI to resolve the selected profile and passes its temporary credentials in memory to Terraform. Keep the login active and run the wrapper again if a session expires. [AWS CLI credential export](https://docs.aws.amazon.com/cli/latest/reference/configure/export-credentials.html)

## Limitations

- The USD 20 budget sends alerts. It cannot cap spend, stop services, close an account, or reserve credits. Billing data and alerts can lag. Forecasts depend on available AWS usage history. Existing AWS costs and future usage are outside the USD 0 incremental estimate. [AWS Budgets best practices](https://docs.aws.amazon.com/cost-management/latest/userguide/budgets-best-practices.html)
- The Free plan credit check is point-in-time. Credits, plan state and external resources can change between the read and apply. An expired Free plan blocks deployment. Free plan balances can run out and AWS can close the account. [AWS Free Tier plans](https://docs.aws.amazon.com/awsaccountbilling/latest/aboutv2/free-tier-plans.html)
- The profile has budget write permissions throughout the run. The terminal prompt governs the wrapper, and the same profile can call Budgets directly. The credit check and the budget write are separate AWS requests.
- Cost estimation covers this specific alert-only resource. The wrapper rejects unpriced resource changes and budget deletes, imports, moves and replacements. A new workload needs separate permissions, a pricing method and a new review. A budget with the same name that already exists outside this stack requires separate reconciliation before deployment.
- Plans and state can contain sensitive values. The wrapper creates the saved plan in a private directory in the system temporary area and removes it on exit or handled failure. A forced termination can leave temporary files behind. Git ignore rules cover local state and common secret files. Keep credentials outside the repository and restrict filesystem access. Use an intact local state when deploying again and avoid concurrent operators for the same account. [Terraform saved plans](https://developer.hashicorp.com/terraform/cli/commands/plan#out-filename)

## Offline checks

```sh
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tests -v
CHECKPOINT_DISABLE=1 terraform -chdir=terraform fmt -check -recursive
CHECKPOINT_DISABLE=1 terraform -chdir=terraform validate
```

The Python suite replaces subprocess calls at the boundary and makes no AWS calls. Terraform validation requires the pinned provider to be installed locally. On a disconnected machine, initialize with `-plugin-dir` pointing at a trusted local provider mirror. Validation checks configuration and provider schemas without planning or applying.
