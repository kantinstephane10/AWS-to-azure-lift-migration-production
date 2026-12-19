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
            python3 tests/check.py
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
  }
  post { always { deleteDir() } }
}
