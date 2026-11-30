#!/bin/bash
set -e

source ./docker.properties

export COMPOSE_PROFILES=test
export PROFILE=docker
export PREFIX="${IMAGE_PREFIX}"
export ALLURE_DOCKER_API=http://allure:5050/
export HEAD_COMMIT_MESSAGE="${HEAD_COMMIT_MESSAGE:-local build}"
export BUILD_URL="${BUILD_URL:-local}"
export EXECUTION_TYPE="${EXECUTION_TYPE:-local}"
export ARCH=$(uname -m)
export BROWSER="${1:-chrome}"

echo "### Browser: $BROWSER ###"

echo "### Stop and remove old containers ###"
docker compose --profile test down --remove-orphans --volumes || true
docker rm -f allure allure-ui selenoid selenoid-ui rcc-e2e 2>/dev/null || true

echo "### Cleanup old Selenoid browser containers ###"
docker ps -a --format '{{.ID}} {{.Image}}' | grep -E 'selenoid|chrome_stable' | awk '{print $1}' | xargs -r docker rm -f 2>/dev/null || true

echo "### Java version ###"
java --version

echo "### Build backend images with Jib ###"
./gradlew clean jibBuildTar -x :rcc-e2e:test -Duser.timezone=UTC

echo "### Load backend images ###"
for module in rcc-auth rcc-gateway rcc-artist rcc-painting rcc-museum rcc-geo rcc-userdata rcc-log-kafka-service; do
  TAR_PATH="$module/build/jib-image.tar"
  if [ -f "$TAR_PATH" ]; then
    docker load -i "$TAR_PATH"
  else
    echo "WARNING: $TAR_PATH not found"
  fi
done

echo "### Build frontend ###"
docker build -t ${PREFIX}/rcc-client:latest ./rcc-client
docker tag ${PREFIX}/rcc-client:latest rcc-client:latest || true

echo "### Build e2e image ###"
docker build -t rcc-e2e:latest -f ./rcc-e2e/Dockerfile .

echo "### Pull Selenoid browsers ###"
docker pull selenoid/vnc_chrome:125.0
docker pull selenoid/vnc_chrome:127.0
docker pull twilio/selenoid:chrome_stable_135
docker pull twilio/selenoid:chrome_stable_140
docker pull selenoid/vnc:firefox_125.0

echo "### Start services ###"
docker compose --profile test up -d

echo "### Wait for Allure ###"
until curl -sf http://localhost:5050/allure-docker-service/projects > /dev/null; do
  sleep 2
done

curl -s -X POST "http://localhost:5050/allure-docker-service/projects" \
  -H "Content-Type: application/json" \
  -d '{"id":"rcc"}' > /dev/null || true

echo "### Containers ###"
docker ps -a

echo ""
echo "Selenoid UI : http://localhost:9099/"
echo "Allure UI   : http://localhost:5252/"
echo "Allure report: http://localhost:5050/allure-docker-service/projects/rcc/reports/latest/index.html"
echo "e2e logs: docker logs -f rcc-e2e"
echo ""

echo "### Waiting for e2e ###"
docker wait rcc-e2e || true

echo "### Upload Allure results ###"
if [ -d "rcc-e2e/build/allure-results" ] && [ "$(ls -A rcc-e2e/build/allure-results 2>/dev/null)" ]; then
  cd rcc-e2e/build/allure-results
  for f in *; do
    [ -f "$f" ] && curl -s -X POST "http://localhost:5050/allure-docker-service/send-results?project_id=rcc&force_project_creation=true" \
      -F "files[]=@$f" > /dev/null
  done
  cd - > /dev/null
  curl -s "http://localhost:5050/allure-docker-service/generate-report?project_id=rcc" > /dev/null
  echo "Allure report ready"
else
  echo "WARNING: allure-results is empty"
fi

echo "### Cleanup browser containers ###"
docker ps -a --format '{{.ID}} {{.Image}}' | grep -E 'selenoid|chrome_stable' | awk '{print $1}' | xargs -r docker rm -f 2>/dev/null || true

echo ""
echo "Allure: http://localhost:5050/allure-docker-service/projects/rcc/reports/latest/index.html"
echo "Done"