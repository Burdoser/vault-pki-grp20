pipeline {
    agent any

    options {
        timestamps()
        buildDiscarder(logRotator(numToKeepStr: '10'))
        timeout(time: 25, unit: 'MINUTES')
        disableConcurrentBuilds()
    }

    parameters {
        string(name: 'IMAGE_TAG', defaultValue: '',
               description: 'Tag optionnel. Vide = <numero de build>-<sha court>')
        booleanParam(name: 'RUN_SCAN', defaultValue: false,
               description: 'Executer le scan Trivy (telecharge la base de vulnerabilites, ~200 Mo)')
        booleanParam(name: 'PUSH', defaultValue: true,
               description: 'Publier l image sur Docker Hub')
        booleanParam(name: 'DEPLOY', defaultValue: true,
               description: 'Deployer sur le cluster K3s')
    }

    environment {
        APP_NAME      = 'vault-demo'
        K8S_NAMESPACE = 'demo'
        KUBECONFIG    = '/var/lib/jenkins/.kube/config'
        VAULT_CA      = '/etc/grp20/vault-root-ca.crt'
    }

    stages {
        stage('Checkout') {
            steps {
                checkout scm
                script {
                    env.GIT_SHORT = sh(script: 'git rev-parse --short HEAD',
                                       returnStdout: true).trim()
                    env.TAG = params.IMAGE_TAG ?: "${env.BUILD_NUMBER}-${env.GIT_SHORT}"
                }
                echo "Tag de l image : ${env.TAG}"
            }
        }

        stage('Lint & tests') {
            steps {
                dir('app') {
                    sh '''
                        set -eu
                        python3 -m py_compile app.py
                        python3 - <<'PY'
import ast
ast.parse(open("app.py").read())
print("syntaxe python OK")
PY
                    '''
                }
            }
        }

        stage('Build image') {
            steps {
                dir('app') {
                    sh '''
                        set -eu
                        docker build -t "$APP_NAME:$TAG" -t "$APP_NAME:latest" .
                        docker image inspect "$APP_NAME:$TAG" >/dev/null
                        echo "Taille image : $(docker image inspect -f '{{.Size}}' "$APP_NAME:$TAG") octets"
                    '''
                }
            }
        }

        stage('Scan Trivy') {
            when { expression { return params.RUN_SCAN } }
            steps {
                sh '''
                    set -eu
                    docker run --rm \
                      -v /var/run/docker.sock:/var/run/docker.sock \
                      aquasec/trivy:latest image \
                      --severity HIGH,CRITICAL --exit-code 0 --no-progress \
                      "$APP_NAME:$TAG" || true
                '''
            }
        }

        stage('Push Docker Hub') {
            when { expression { return params.PUSH } }
            steps {
                withCredentials([usernamePassword(
                        credentialsId: 'dockerhub-token',
                        usernameVariable: 'DH_USER',
                        passwordVariable: 'DH_TOKEN')]) {
                    sh '''
                        set -eu
                        FULL_IMAGE="$DH_USER/$APP_NAME:$TAG"
                        docker tag "$APP_NAME:$TAG" "$FULL_IMAGE"
                        docker tag "$APP_NAME:$TAG" "$DH_USER/$APP_NAME:latest"
                        echo "$DH_TOKEN" | docker login -u "$DH_USER" --password-stdin
                        docker push "$FULL_IMAGE"
                        docker push "$DH_USER/$APP_NAME:latest"
                        docker logout
                        echo "$FULL_IMAGE" > "$WORKSPACE/pushed_image.txt"
                    '''
                }
            }
        }

        stage('Deploy K3s') {
            when { expression { return params.DEPLOY } }
            steps {
                sh '''
                    set -eu
                    if [ -f pushed_image.txt ]; then
                      IMAGE=$(cat pushed_image.txt)
                    else
                      IMAGE="$APP_NAME:$TAG"
                      echo "Pas de publication Docker Hub : import de l image locale dans k3s"
                      docker save "$IMAGE" | sudo -n k3s ctr images import -
                    fi
                    echo "Deploiement de $IMAGE"
                    sed "s#IMAGE_PLACEHOLDER#${IMAGE}#g" k8s/app.yaml \
                      | kubectl -n "$K8S_NAMESPACE" apply -f -
                    kubectl -n "$K8S_NAMESPACE" rollout status deployment/vault-demo --timeout=240s
                '''
            }
        }

        stage('Verifier certificat et HTTPS') {
            when { expression { return params.DEPLOY } }
            steps {
                sh '''
                    set -eu
                    kubectl -n "$K8S_NAMESPACE" get deploy,svc,ingress,certificate

                    READY=$(kubectl -n "$K8S_NAMESPACE" get certificate app-tls \
                      -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')
                    echo "Certificat app-tls Ready=$READY"
                    test "$READY" = "True"

                    NODE_IP=$(kubectl get node -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
                    NODE_PORT=$(kubectl -n kube-system get svc traefik \
                      -o jsonpath='{.spec.ports[?(@.name=="websecure")].nodePort}')
                    echo "Test HTTPS https://app.grp20.local:${NODE_PORT}"

                    curl -fsS --cacert "$VAULT_CA" \
                      --resolve "app.grp20.local:${NODE_PORT}:${NODE_IP}" \
                      "https://app.grp20.local:${NODE_PORT}/healthz"
                    echo
                    echo "Secret lu depuis Vault via AppRole :"
                    curl -fsS --cacert "$VAULT_CA" \
                      --resolve "app.grp20.local:${NODE_PORT}:${NODE_IP}" \
                      "https://app.grp20.local:${NODE_PORT}/secret"
                    echo
                '''
            }
        }
    }

    post {
        success {
            echo "OK : ${env.APP_NAME}:${env.TAG} deployee dans ${env.K8S_NAMESPACE}"
        }
        failure {
            sh '''
                kubectl -n "$K8S_NAMESPACE" describe pods \
                  -l app.kubernetes.io/name=vault-demo 2>/dev/null | tail -40 || true
            '''
        }
        always {
            sh 'docker image prune -f >/dev/null 2>&1 || true'
        }
        cleanup {
            deleteDir()
        }
    }
}
