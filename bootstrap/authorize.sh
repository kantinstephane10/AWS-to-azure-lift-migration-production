#!/usr/bin/env bash
# Run once in AWS CloudShell under an authorized IAM administrator.
set -euo pipefail
umask 077
export AWS_DEFAULT_REGION=us-east-1 AWS_PAGER=''
account=$(aws sts get-caller-identity --query Account --output text)
[[ $account =~ ^[0-9]{12}$ ]] || exit 1
role=KantinMigrationStorageBootstrap
issuer=token.actions.githubusercontent.com
provider="arn:aws:iam::$account:oidc-provider/$issuer"
dir=$(mktemp -d)
trap 'rm -rf -- "$dir"' EXIT
if aws iam get-role --role-name "$role" > /dev/null 2>"$dir/error"; then
  echo 'Role already exists. Inspect it in IAM before reuse. No policy overwritten.' >&2
  exit 1
fi
grep -q NoSuchEntity "$dir/error" || { cat "$dir/error" >&2; exit 1; }
if aws iam get-open-id-connect-provider --open-id-connect-provider-arn "$provider" > "$dir/provider" 2>"$dir/error"; then
  jq -e '.ClientIDList | index("sts.amazonaws.com") != null' "$dir/provider" >/dev/null || { echo 'Existing provider lacks sts.amazonaws.com audience'; exit 1; }
else
  grep -q NoSuchEntity "$dir/error" || { cat "$dir/error" >&2; exit 1; }
  aws iam create-open-id-connect-provider --url "https://$issuer" --client-id-list sts.amazonaws.com >/dev/null
fi
cat > "$dir/trust" <<JSON
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Federated":"$provider"},"Action":"sts:AssumeRoleWithWebIdentity","Condition":{"StringEquals":{
  "$issuer:aud":"sts.amazonaws.com",
  "$issuer:sub":["repo:kantinstephane10@144075112/AWS-to-azure-lift-migration-production@1503772388:ref:refs/heads/main","repo:kantinstephane10/AWS-to-azure-lift-migration-production:ref:refs/heads/main"]
}}}]}
JSON
cat > "$dir/permissions" <<JSON
{"Version":"2012-10-17","Statement":[
 {"Effect":"Allow","Action":["cloudformation:CreateStack","cloudformation:DescribeStacks","cloudformation:DescribeStackEvents","cloudformation:DescribeStackResources"],"Resource":"arn:aws:cloudformation:us-east-1:$account:stack/kantin-migration-storage/*"},
 {"Effect":"Allow","Action":["s3:CreateBucket","s3:ListBucket","s3:GetBucketLocation","s3:GetBucketVersioning","s3:PutBucketVersioning","s3:GetBucketPublicAccessBlock","s3:PutBucketPublicAccessBlock","s3:GetEncryptionConfiguration","s3:PutEncryptionConfiguration","s3:GetBucketOwnershipControls","s3:PutBucketOwnershipControls","s3:TagResource","s3:ListTagsForResource","s3:GetBucketTagging","s3:PutBucketTagging","s3:GetBucketAcl","s3:GetBucketPolicy","s3:GetBucketLogging","s3:GetBucketNotification","s3:GetBucketCORS","s3:GetBucketWebsite","s3:GetReplicationConfiguration","s3:GetBucketObjectLockConfiguration","s3:GetBucketRequestPayment","s3:GetLifecycleConfiguration","s3:PutLifecycleConfiguration"],"Resource":["arn:aws:s3:::kantin-migration-tfstate-1503772388","arn:aws:s3:::kantin-migration-webassets-1503772388"]}
]}
JSON
aws iam create-role --role-name "$role" --assume-role-policy-document "file://$dir/trust" >/dev/null
aws iam put-role-policy --role-name "$role" --policy-name MigrationBuckets --policy-document "file://$dir/permissions"
echo "AWS_BOOTSTRAP_ROLE_ARN=arn:aws:iam::$account:role/$role"
