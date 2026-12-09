# buildNumber 를 build-info 브랜치로 분리 (PC마다 Jenkins 설정)

Jenkins "update argocd manifest" job 이 이미지 buildNumber 를 커밋할 때마다 develop 이력이 쌓였다.
2026-12-10 부터 buildNumber 파일은 같은 repo 의 **orphan 브랜치 `build-info`** 에만 있다. develop 에는 없다.

## 구조

- `build-info` 브랜치: `bluesky-project_subchart/subchart_<env>/buildInfo-<이름>/values.yaml` (경로는 예전 develop 과 같다)
- `argocd_application/templates/applications.yaml`: bluesky 앱은 ArgoCD multi-source 로 두 소스를 쓴다.
  - 차트 소스: develop 의 `bluesky-project_subchart`
  - `ref: build` 소스: `build-info` 브랜치. valueFile `$build/bluesky-project_subchart/subchart_<env>/buildInfo-*/values.yaml` 로 읽는다
- 브랜치 이름은 `argocd_application/values.yaml` 의 `buildInfoRevision`
- multi-source 는 ArgoCD 2.6 이상이 필요하다 (work 는 v3.6.2)

develop 템플릿이 두 PC 에 함께 적용되므로, **다른 PC 의 Jenkins 도 아래처럼 바꿔야 그 PC 배포가 이어진다.**
바꾸기 전에는 그 PC 의 job 이 develop 에서 buildInfo 파일을 찾지 못해 실패한다(이미지 빌드는 되지만 배포는 멈춘다).

## Jenkins "update argocd manifest" job 변경 (PC마다)

대상: `bluesky-project » bluesky-project ci develop update argocd manifest`, `bluesky-cloud » bluesky-cloud ci develop update argocd manifest`
work PC 는 2026-12-10 적용했다. home PC 는 아래를 직접 한다.

1. 소스 코드 관리 > Branches to build: `*/develop` 을 `*/build-info` 로 바꾼다.
2. Execute shell 의 `git commit ...` 아래(push·refresh 부분)를 아래로 바꾼다. 위쪽 yq 부분은 그대로 둔다(경로가 같다).
   ```sh
   # buildNumber goes to the build-info branch, not develop (develop: docs/runbooks/build-info-branch.md)
   # rebase first: the other PC's Jenkins pushes to the same branch
   git fetch origin build-info develop
   git rebase origin/build-info
   # push here (not Git Publisher) so the ArgoCD refresh below runs after the push
   git push origin HEAD:build-info
   # the refresh script lives on develop
   git show origin/develop:scripts/argocd-refresh.sh | sh -s -- bluesky-api- bluesky-web-   # bluesky-cloud job 은 bluesky-cloud-
   ```
3. 주석은 ASCII 로 쓴다. config.xml 을 API 로 올리면 한글이 깨져 500 오류가 난다.

API 로 바꿀 때: `config.xml` GET → 위 두 곳 치환 → 같은 세션 쿠키로 `/crumbIssuer/api/json` 의 crumb 헤더를 붙여 `config.xml` POST.

확인: CI 를 한 번 돌리고 manifest job 콘솔에서 `HEAD -> build-info` push 와 `refresh bluesky-...` 줄을 본다.
ArgoCD 앱의 sync revision 두 개 중 `build-info` 쪽이 방금 커밋으로 바뀐다.

## 손으로 buildNumber 를 바꾸거나 되돌릴 때

```sh
git fetch origin build-info
git switch build-info          # orphan 브랜치라 develop 파일이 작업 트리에서 사라진다. 끝나면 git switch develop
# values.yaml 수정 또는 git revert <commit>
git push origin build-info
```

## 새 PC 를 붙일 때

`bootstrap/root-<env>.yaml` 등록은 예전과 같다. 그 env 의 buildInfo 가 `build-info` 브랜치에 없으면 먼저
`bluesky-project_subchart/subchart_<env>/buildInfo-*/values.yaml` 을 `build-info` 브랜치에 추가한다.
