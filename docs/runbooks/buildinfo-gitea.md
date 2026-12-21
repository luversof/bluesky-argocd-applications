# buildNumber 를 PC별 로컬 gitea 에 둔다 (PC마다 한 번)

Jenkins "update argocd manifest" job 이 이미지 buildNumber 를 develop 에 커밋해 GitHub 이력이 빌드 커밋으로 덮였다.
2026-12-10 부터 buildNumber 는 **PC마다 클러스터 안에 띄운 gitea** 의 repo `luversof/bluesky-buildinfo` 에만 커밋한다.

## 구조

- gitea: `opensource/gitea` (ArgoCD 앱 `gitea`). 데이터는 VM 내부 local-path PVC `gitea-data-local-pvc`.
  - 클러스터 안 주소 `http://gitea-service.opensource:3000`, 웹 UI `https://gitea.bluesky.local` (hosts 에 추가해야 열린다)
- repo `luversof/bluesky-buildinfo` (공개, 브랜치 `main`)
  ```
  buildInfo-bluesky-project/values.yaml
  buildInfo-bluesky-cloud/values.yaml
  ```
  파일 내용은 buildNumber 하나뿐이다. `host`, `buildVersion` 은 develop 의 `bluesky-project/values.yaml` 기본값이다.
  ```yaml
  bluesky-project:
    image:
      buildNumber: 394
  ```
- `argocd_application/templates/applications.yaml`: bluesky 앱은 multi-source 다.
  차트는 GitHub develop 에서, valueFile `$build/buildInfo-<이름>/values.yaml` 은 `ref: build` 소스(gitea repo)에서 읽는다.
  repo 주소는 `argocd_application/values.yaml` 의 `buildInfoRepoURL`.
- 왜 같은 GitHub repo 의 다른 브랜치가 아닌가: ArgoCD(3.6.2 확인)는 한 앱 안에서 같은 repo 를 다른 revision 으로 `$ref` 참조하지 못한다
  (`cannot reference a different revision of the same repository`). URL 표기를 바꿔도 정규화돼서 막힌다.

두 PC 모두 2026-12-10 에 1~4 를 마쳤다. 새로 구성하는 PC는 다시 해야 한다. Rancher Desktop 을 초기화했을 때의 전체 순서는 `rancher-desktop-reset.md` 에 있다.

**1~4 를 하기 전의 PC 는 bluesky 앱이 `Unknown` 이 되어 배포가 멈춘다** (떠 있는 pod 는 그대로).

## 1. gitea 계정과 토큰 (사람이 한다)

gitea 앱은 develop 의 `argocd_application/values.yaml` 에 있어 root 앱이 자동으로 띄운다. pod 가 Ready 인지 먼저 본다.

```sh
kubectl -n opensource rollout status deploy/gitea-deployment
# 관리자 계정. 출력되는 비밀번호는 웹 UI 로그인용으로 보관한다
kubectl -n opensource exec deploy/gitea-deployment -- gitea admin user create --admin --username luversof --email <메일> --random-password --must-change-password=false
# Jenkins push 용 토큰. 출력은 한 번만 보인다
kubectl -n opensource exec deploy/gitea-deployment -- gitea admin user generate-access-token --username luversof --token-name jenkins --scopes write:repository --raw
```

## 2. Jenkins credential (사람이 한다)

Jenkins 관리 > Credentials > System > Global credentials > Add Credentials

- Kind: Username with password
- Username: `luversof` (**gitea 사용자 이름과 같아야 한다**. 다르면 `user does not exist` 로 401)
- Password: 1 의 토큰만, 앞뒤 공백 없이 (토큰이 틀리면 gitea 가 비밀번호로 보고 `user's password is invalid` 로 401)
- ID: `gitea-buildinfo` 권장. 비워 두면 UUID 가 생긴다(work 는 `8b507551-6477-4ccd-a39f-8077d71126b5`). ID 는 나중에 못 바꾸니 3 에서 실제 ID 를 쓴다

토큰 확인: `kubectl -n opensource port-forward svc/gitea-service 3000:3000` 을 띄우고 `curl -u luversof:<토큰> http://localhost:3000/api/v1/user` 가 사용자 JSON 이면 맞다.
계정 이름을 바꿀 때(CLI 에 없음): `curl -u <옛이름> -X POST -H "Content-Type: application/json" -d "{\"new_username\":\"<새이름>\"}" http://localhost:3000/api/v1/admin/users/<옛이름>/rename` (토큰은 유지된다)

## 3. Jenkins "update argocd manifest" job 두 개

대상: `bluesky-project » bluesky-project ci develop update argocd manifest`, `bluesky-cloud » bluesky-cloud ci develop update argocd manifest`

1. 소스 코드 관리는 그대로 둔다 (GitHub develop, `githubcredential`). `scripts/argocd-refresh.sh` 를 쓰려고 받는다. GitHub 에는 더 push 하지 않는다.
2. Build Environment 의 "Git Username and Password" Credentials 를 `githubcredential` 에서 2 의 credential 로 바꾼다.
3. Execute shell 전체를 아래로 바꾼다. bluesky-cloud job 은 `targetbuildInfo="buildInfo-bluesky-cloud"`, 마지막 줄 인자 `bluesky-cloud- bluesky-boot-`.
   ```sh
   echo ${imageBuildNumber}

   targetbuildInfo="buildInfo-bluesky-project"
   # buildNumber goes to this PC's local gitea, not GitHub (develop: docs/runbooks/buildinfo-gitea.md)
   # the first push creates the repo (gitea ENABLE_PUSH_CREATE_USER)
   repo=http://gitea-service.opensource:3000/luversof/bluesky-buildinfo.git
   rm -rf buildinfo
   git clone -q "$repo" buildinfo || git init -q -b main buildinfo
   mkdir -p "buildinfo/${targetbuildInfo}"
   printf 'bluesky-project:\n  image:\n    buildNumber: %s\n' "${imageBuildNumber}" > "buildinfo/${targetbuildInfo}/values.yaml"
   cat "buildinfo/${targetbuildInfo}/values.yaml"
   git -C buildinfo add -A
   git -C buildinfo commit -q -m "change ${targetbuildInfo} buildNumber : ${imageBuildNumber}"
   git -C buildinfo push "$repo" HEAD:main
   sh scripts/argocd-refresh.sh bluesky-api- bluesky-web-
   ```
4. 주석은 ASCII 로 쓴다. config.xml 을 API 로 올리면 한글이 깨져 500 오류가 난다.

API 로 바꿀 때: `config.xml` GET → 위 두 곳 치환 → `config.xml` POST. 익명은 403 이므로(`local-only-access.md`) Jenkins 관리자 계정의 API token 으로 `curl -u <계정>:<token>` 을 쓴다. 이때 crumb 는 필요 없다.

## 4. repo 첫 내용 (seed)

두 job 을 `imageBuildNumber` = 지금 떠 있는 번호로 한 번씩 직접 실행한다. 첫 push 가 repo 를 만든다.
지금 번호는 deployment 이미지 태그 끝 숫자다.

```sh
kubectl get deploy -A -o custom-columns=N:.metadata.name,IMG:.spec.template.spec.containers[0].image | grep -E 'bluesky-(api-stock|cloud-gateway)'
```

다른 PC 에서 새로 추가된 앱은 이 PC 의 zot 에 이미지가 없어 seed 번호로 `ImagePullBackOff` 가 난다.
그 앱의 ci job(예: `bluesky-cloud ci develop`)을 한 번 돌리면 새 번호로 이미지가 올라가고 배포된다.

확인: 웹 UI 또는 `git ls-remote http://gitea-service.opensource:3000/luversof/bluesky-buildinfo.git` (클러스터 안),
ArgoCD 에서 bluesky 앱이 `Synced` 이고 condition 이 없다.

## 손으로 buildNumber 를 바꾸거나 되돌릴 때

gitea 웹 UI 에서 파일을 고치거나, 클러스터 안에서 clone 해 커밋한다. 이력도 웹 UI 에서 본다.

## gitea 데이터를 잃었을 때

이력만 사라진다. 1 의 계정·토큰을 다시 만들고(토큰이 바뀌면 2 도), 4 를 다시 한다.
