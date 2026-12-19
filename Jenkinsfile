pipeline {
  agent { label 'terraform-linux' }
  options {
    disableConcurrentBuilds()
    timeout(time: 10, unit: 'HOURS')
    skipDefaultCheckout(true)
  }
  parameters {
    choice(name: 'MODE', choices: ['CHECK','PLAN','APPLY'], description: 'Use only trusted main for deployment')
  }
  stages {
    stage('Checkout') { steps { deleteDir(); checkout scm } }
    stage('Verify twice') {
      steps {
        sh '''
          set -eu
          terraform -chdir=infra init -backend=false -input=false -lockfile=readonly
          for pass in 1 2; do
            if [ -n "${TOOPLATE_CACHE_DIR:-}" ]; then
              python3 tests/check.py "$TOOPLATE_CACHE_DIR"
            else
              python3 tests/check.py
            fi
            python3 -m unittest discover -s tests -p 'test_*.py'
            terraform -chdir=infra fmt -check
            terraform -chdir=infra validate
            terraform -chdir=infra test
          done
        '''
      }
    }
    stage('Plan') {
      when { expression { params.MODE != 'CHECK' } }
      steps {
        script { if (env.BRANCH_NAME != 'main') { error('Trusted main only') } }
        withCredentials([file(credentialsId: 'migration-inputs', variable: 'INPUTS')]) {
          sh '''
            set -eu
            terraform -chdir=infra init -reconfigure -input=false -lockfile=readonly -backend-config="bucket=$STATE_BUCKET" -backend-config="key=migration/prod.tfstate" -backend-config="region=us-east-1" -backend-config="encrypt=true"
            terraform -chdir=infra plan -input=false -var-file="$INPUTS" -out=approved.tfplan
          '''
        }
      }
    }
    stage('Deploy approved plan') {
      when { expression { params.MODE == 'APPLY' } }
      steps {
        input message: 'Review replacements, cost, identities and backup status before applying', submitter: 'migration-approvers'
        timeout(time: 8, unit: 'HOURS') {
          sh 'terraform -chdir=infra apply -input=false approved.tfplan'
        }
      }
    }
    stage('Verify deployed applications') {
      when { expression { params.MODE == 'APPLY' } }
      steps {
        timeout(time: 30, unit: 'MINUTES') {
          sh '''
            set -eu
            check_endpoint() {
              endpoint="$1"
              attempt=1
              while [ "$attempt" -le 20 ]; do
                if python3 tests/smoke.py "$endpoint" && python3 tests/smoke.py "$endpoint"; then
                  return 0
                fi
                attempt=$((attempt + 1))
                sleep 30
              done
              return 1
            }
            if [ "$(terraform -chdir=infra output -json azure_backends_registered)" = true ]; then
              check_endpoint "http://$(terraform -chdir=infra output -raw gateway)"
              echo "AWS may be quiesced after migration; verify rollback health separately."
            else
              check_endpoint "http://$(terraform -chdir=infra output -raw alb)"
              echo "Azure gateway test deferred until both migrated VMs are registered."
            fi
          '''
        }
      }
    }
  }
  post { always { deleteDir() } }
}
