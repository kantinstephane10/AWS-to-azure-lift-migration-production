#!/usr/bin/env bash
set -euo pipefail
export AWS_DEFAULT_REGION=us-east-1 AWS_REGION=us-east-1 AWS_PAGER=''
stack=kantin-migration-storage
owner=$(aws sts get-caller-identity --query Account --output text)
[[ $owner =~ ^[0-9]{12}$ ]] || exit 1
err=$(mktemp)
trap 'rm -f "$err"' EXIT
if status=$(aws cloudformation describe-stacks --stack-name "$stack" --query 'Stacks[0].StackStatus' --output text 2>"$err"); then
  case "$status" in
    CREATE_COMPLETE|UPDATE_COMPLETE|CREATE_IN_PROGRESS) echo "Existing stack $status" ;;
    *) echo "Inspect stack status $status before retrying"; exit 1 ;;
  esac
else
  grep -q 'does not exist' "$err" || { cat "$err" >&2; exit 1; }
  aws cloudformation create-stack --stack-name "$stack" --template-body file://bootstrap/storage.yml --on-failure DO_NOTHING --enable-termination-protection >/dev/null
fi
aws cloudformation wait stack-create-complete --stack-name "$stack" || {
  aws cloudformation describe-stack-events --stack-name "$stack" --query 'StackEvents[?ResourceStatus==`CREATE_FAILED`].[LogicalResourceId,ResourceStatusReason]' --output table
  exit 1
}
for bucket in kantin-migration-tfstate-1503772388 kantin-migration-webassets-1503772388; do
  read_config() { aws s3api "$1" --bucket "$bucket" --expected-bucket-owner "$owner" --output json; }
  read_config get-bucket-location | jq -e '.LocationConstraint == null' >/dev/null
  read_config get-bucket-versioning | jq -e '.Status=="Enabled"' >/dev/null
  read_config get-public-access-block | jq -e '.PublicAccessBlockConfiguration | .BlockPublicAcls and .BlockPublicPolicy and .IgnorePublicAcls and .RestrictPublicBuckets' >/dev/null
  read_config get-bucket-ownership-controls | jq -e '.OwnershipControls.Rules[0].ObjectOwnership=="BucketOwnerEnforced"' >/dev/null
  read_config get-bucket-encryption | jq -e '.ServerSideEncryptionConfiguration.Rules[0].ApplyServerSideEncryptionByDefault.SSEAlgorithm=="AES256"' >/dev/null
  echo "Verified $bucket in us-east-1" | tee -a "$GITHUB_STEP_SUMMARY"
done
