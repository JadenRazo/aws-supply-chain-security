# The bucket name holds an account number, so it is not written here. Pass it at init:
#   terraform init -backend-config="bucket=<state bucket>"
# apply.yml passes the repository secret TF_STATE_BUCKET. The bucket itself belongs to
# the _backend stack of sre-landing-zone, in the management account.
terraform {
  backend "s3" {
    key          = "aws-supply-chain-security/terraform.tfstate"
    region       = "us-west-2"
    encrypt      = true
    use_lockfile = true
  }
}
