#!/usr/bin/env bash
# push 전 검사. 모든 차트가 PC별로 렌더링되는지 보고,
# argocd_application 차트가 PC별로 등록하는 Application 목록을 기대 목록(apps-<env>.txt)과 비교한다.
# 목록이 의도대로 바뀐 것이면 --update 로 기대 목록을 갱신하고 함께 커밋한다.
set -euo pipefail
cd "$(dirname "$0")/.."
rc=0
# 의존 차트를 charts/ 에 넣은 복사본으로 렌더링한다(저장소에 charts/ 를 만들지 않는다)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp -r bluesky-project_subchart "$tmp"
mkdir "$tmp/bluesky-project_subchart/charts"
cp -r bluesky-project "$tmp/bluesky-project_subchart/charts"
for values in bluesky-project_subchart/subchart/*/values.yaml; do
  helm template app "$tmp/bluesky-project_subchart" -f "$values" >/dev/null || { echo "렌더링 실패: $values" >&2; rc=1; }
done
for env in home work; do
  for chart in opensource/*/; do
    args=()
    if [ -f "${chart}values-$env.yaml" ]; then args=(-f "${chart}values-$env.yaml"); fi
    helm template app "$chart" "${args[@]}" >/dev/null || { echo "렌더링 실패: $chart ($env)" >&2; rc=1; }
  done
  actual=$(helm template root argocd_application --set env="$env" | sed -n 's/^  name: //p' | sort)
  if [ "${1:-}" = "--update" ]; then
    printf '%s\n' "$actual" > "scripts/apps-$env.txt"
  elif ! diff -u "scripts/apps-$env.txt" <(printf '%s\n' "$actual") --label "apps-$env.txt" --label "rendered $env"; then
    rc=1
  fi
done
[ "$rc" = 0 ] && echo "OK: 모든 차트가 렌더링되고 home/work 목록이 기대와 같다"
exit "$rc"
