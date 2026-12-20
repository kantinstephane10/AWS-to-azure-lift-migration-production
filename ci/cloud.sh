#!/usr/bin/env bash
set -euo pipefail
umask 077
[[ $GITHUB_EVENT_NAME == workflow_dispatch && $GITHUB_REF == refs/heads/main ]] || exit 1
: "${STATE_BUCKET:?}" "${ARM_CLIENT_ID:?}" "${ARM_SUBSCRIPTION_ID:?}" "${ARM_TENANT_ID:?}"
[[ $STATE_BUCKET =~ ^[a-z0-9][a-z0-9.-]+$ ]] || exit 1
if [[ $MODE == APPLY ]]; then
  [[ $RECEIPT =~ ^([0-9]+-[0-9]+)-([a-f0-9]{64})$ ]] || { echo 'Invalid PLAN receipt'; exit 1; }
  id=${BASH_REMATCH[1]}
  digest=${BASH_REMATCH[2]}
elif [[ $MODE == PLAN ]]; then
  : "${TF_VAR_sql_password:?Set SQL_PASSWORD in planning}" "${CONFIG_JSON:?Set MIGRATION_INPUTS}"
  id="$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT"
else
  exit 1
fi
dir=$(mktemp -d)
trap 'rm -rf -- "$dir"' EXIT
base="s3://$STATE_BUCKET/migration/plans/$GITHUB_SHA/$id"
tf() { terraform -chdir=infra "$@"; }
# Require genuine, checksum-pinned archives before either cloud operation.
: "${ASSET_BUCKET:?Set ASSET_BUCKET to the private site bucket}"
[[ $ASSET_BUCKET =~ ^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$ && $ASSET_BUCKET != "$STATE_BUCKET" ]] || exit 1
mkdir "$dir/sites"
while read -r hash filename || [[ -n $filename ]]; do
  [[ $filename =~ ^[0-9]+_[a-z_]+[.]zip$ ]] || exit 1
  aws s3 cp "s3://$ASSET_BUCKET/migration/sites/$filename" "$dir/sites/$filename" --only-show-errors
done < apps/SHA256SUMS
python3 tests/check.py "$dir/sites"
export TF_VAR_asset_bucket="$ASSET_BUCKET"
tf init -reconfigure -lockfile=readonly -backend-config="bucket=$STATE_BUCKET" -backend-config=key=migration/prod.tfstate -backend-config=region=us-east-1 -backend-config=encrypt=true
if [[ $MODE == PLAN ]]; then
  jq -e 'type=="object" and (has("sql_password")|not) and (has("asset_bucket")|not)' <<< "$CONFIG_JSON" >/dev/null
  printf '%s' "$CONFIG_JSON" > "$dir/inputs.tfvars.json"
  tf plan -lock-timeout=5m -no-color -var-file="$dir/inputs.tfvars.json" -out="$dir/plan" > "$dir/review" 2>&1 || {
    aws s3 cp "$dir/review" "$base/error.txt" --only-show-errors
    echo "Plan failed. Inspect private migration/plans/$GITHUB_SHA/$id/error.txt"
    exit 1
  }
  tf show -no-color "$dir/plan" > "$dir/review"
  sha=$(sha256sum "$dir/plan" | cut -d' ' -f1)
  aws s3 cp "$dir/plan" "$base/plan" --only-show-errors
  aws s3 cp "$dir/review" "$base/review.txt" --only-show-errors
  printf 'Review private S3 object `migration/plans/%s/%s/review.txt` before APPLY.\n\nReceipt: `%s-%s`\n' "$GITHUB_SHA" "$id" "$id" "$sha" >> "$GITHUB_STEP_SUMMARY"
else
  aws s3 cp "$base/plan" "$dir/plan" --only-show-errors
  echo "$digest  $dir/plan" | sha256sum -c -
  tf show -json "$dir/plan" | jq -e --arg bucket "$ASSET_BUCKET" '.variables.asset_bucket.value == $bucket' >/dev/null
  unset TF_VAR_sql_password CONFIG_JSON
  tf apply -lock-timeout=5m -no-color "$dir/plan" > "$dir/result" 2>&1 || {
    aws s3 cp "$dir/result" "$base/apply-$GITHUB_RUN_ID.txt" --only-show-errors
    echo "Apply failed. Inspect private migration/plans/$GITHUB_SHA/$id/apply-$GITHUB_RUN_ID.txt"
    exit 1
  }
fi
