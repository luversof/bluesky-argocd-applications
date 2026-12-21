# Rancher Desktop 초기화 후 다시 구성하기

Rancher Desktop 을 초기화(Factory Reset, Reset Kubernetes)하거나 새 PC 를 구성할 때 쓴다.
ArgoCD 만 설치해서는 돌아오지 않는다. DB 와 이미지가 클러스터 안 디스크(`local-path`)에 있어 함께 지워진다.

복원 명령(5단계)은 2026-12-21 에 임시 컨테이너에 실제 백업을 넣어 시험했다. 초기화부터 끝까지 통째로 해 본 적은 없다.

| 남는다 (Windows 디스크) | 지워진다, 백업 있음 | 지워진다, 백업 없음 |
| --- | --- | --- |
| Jenkins(설정·job·credential), Grafana, Redis, PoE 데이터, Windows hosts | postgres, mariadb, mssql, mongo, Reposilite 설정·계정 | bluesky 라이브러리 jar, zot 이미지, gitea, Loki 로그, Tempo 추적, Prometheus 지표 |

SonarQube 는 postgres 에서 돌아온다(검색 색인은 스스로 다시 만든다).

- 명령은 **Git Bash** 에서 repo 루트 기준으로 실행한다. PowerShell 5.1 의 파이프는 압축 파일을 깨뜨린다.
- 백업 폴더를 먼저 정한다. 새 터미널을 열 때마다 다시 한다: home `B=/d/dev/data/backup`, work `B=/c/data/backup`
- **이 repo 는 공개다. 키, 토큰, 비밀번호를 여기에 적지 않는다.**

## 초기화 전

1. DB 를 지금 백업한다. 매일 18시 백업은 PC 가 절전이던 시간만큼 늦게 돌아서, 최신 파일이 하루 전 것일 수 있다.

   ```sh
   for d in postgres-19 mariadb mssql mongo reposilite; do
     kubectl -n opensource create job $d-backup-reset --from=cronjob/$d-backup
   done
   kubectl -n opensource wait --for=condition=complete --timeout=300s \
     job/{postgres-19,mariadb,mssql,mongo,reposilite}-backup-reset
   ls -lt $B/postgres/19 $B/mariadb $B/mssql $B/mongo $B/reposilite | head -40
   ```

2. 암호화 키를 repo 밖에 내보낸다. 두 PC 가 같은 키를 쓴다. 이 키가 없으면 복원한 DB 의 `{text}` 값을 풀 수 없다.

   ```sh
   kubectl get secret bluesky-crypto -n default -o json | python -c "
   import json,sys
   d=json.load(sys.stdin); d['metadata']={'name':'bluesky-crypto','namespace':'default'}; print(json.dumps(d))" > ~/bluesky-crypto.json
   ```

   이미 초기화했다면 다른 PC 에서 이 명령으로 내보내 옮긴다.

## 초기화 후

### 1. zot 을 http 로 받게 허용한다

VM 의 `/etc/docker/daemon.json` 에 아래 항목을 더하고(`rdctl shell sh -c 'vi /etc/docker/daemon.json'`) Rancher Desktop 을 재시작한다.
없으면 bluesky 이미지를 받지 못한다. 이유는 `docs/adr/0002-reposilite-zot-internal-http.md`.

```json
"insecure-registries": ["zot.bluesky.local:5000"]
```

새 PC 라면 Windows hosts 에 `*.bluesky.local` 이름들도 `127.0.0.1` 로 넣는다.

Rancher Desktop 을 새로 설치했다면 방화벽 허용 규칙이 다시 생겼을 수 있다. `local-only-access.md` 의 1 을 한다.
새 PC 라면 Jenkins 가 뜬 뒤 2 도 한다.

### 2. ArgoCD 를 설치한다

`bluesky-kubernetes` repo 의 `argocd` 폴더에서 실행한다(파일을 상대 경로로 읽는다).

```sh
cd ../bluesky-kubernetes/argocd && cmd //c argocd.bat && cd -
kubectl -n argocd rollout status deploy/argocd-server
```

### 3. Secret 을 넣는다

git 에 없는 Secret 은 이 두 가지뿐이다.

```sh
kubectl apply -f ~/bluesky-crypto.json
kubectl describe secret bluesky-crypto -n default   # 키 2개: bluesky-boot.crypto.text.password, .salt
rm ~/bluesky-crypto.json                            # 키가 들어 있다. 옮길 때 쓴 사본도 지운다

for ns in default argocd; do
  kubectl create secret tls tls-secret -n $ns \
    --cert="$USERPROFILE/_wildcard.bluesky.local+3.pem" --key="$USERPROFILE/_wildcard.bluesky.local+3-key.pem"
done
```

- `bluesky-crypto` 가 없으면 bluesky 앱의 pod 가 `ContainerCreating` 에 멈춘다.
- 인증서는 mkcert 로 만든 것이다. home 것은 2027-04-05 에 만료된다.

### 4. root 앱을 등록한다

```sh
kubectl apply -n argocd -f bootstrap/root-home.yaml   # work 는 root-work.yaml
kubectl -n argocd get applications
```

opensource 앱이 뜨기를 기다린다. bluesky 앱은 아직 `Unknown` 이거나 `ImagePullBackOff` 인 것이 정상이다.

### 5. DB 를 복원한다

postgres 를 먼저 한다. config 값, DB 접속 정보, SonarQube 가 여기에 있다.

```sh
gunzip -c "$(ls -t $B/postgres/19/*.sql.gz | head -1)" | kubectl -n opensource exec -i deploy/postgres-19-deployment -- \
  sh -c 'psql -U "$POSTGRES_USER" -d postgres -q'
# role "root" already exists, database "root" already exists 두 오류는 정상이다

gunzip -c "$(ls -t $B/mariadb/*.sql.gz | head -1)" | kubectl -n opensource exec -i deploy/mariadb-deployment -- \
  sh -c 'mariadb -uroot -p"$MARIADB_ROOT_PASSWORD"'

cat "$(ls -t $B/mongo/*.archive.gz | head -1)" | kubectl -n opensource exec -i deploy/mongo-deployment -- \
  mongorestore --archive --gzip

for db in connection_info sonarqube; do
  cat "$(ls -t $B/mssql/$db-*.bak | head -1)" | kubectl -n opensource exec -i deploy/mssql-deployment -- \
    sh -c "cat > /tmp/$db.bak"
  kubectl -n opensource exec deploy/mssql-deployment -- sh -c \
    "/opt/mssql-tools18/bin/sqlcmd -C -b -S localhost -U sa -P \"\$MSSQL_SA_PASSWORD\" -Q \"RESTORE DATABASE [$db] FROM DISK = N'/tmp/$db.bak'\" && rm /tmp/$db.bak"
done

# Reposilite 설정과 배포 계정. jar 는 백업에 없어 7단계에서 다시 만든다
gunzip -c "$(ls -t $B/reposilite/*.tar.gz | head -1)" | kubectl -n opensource exec -i deploy/reposilite-deployment -- \
  sh -c 'tar -xf - -C /app/data'
kubectl -n opensource rollout restart deploy/reposilite-deployment deploy/sonarqube-deployment
```

mssql 은 `Login timeout expired` 로 막힐 수 있다. 시험에서 `MSSQL_COLLATION` 없이 띄운 서버는 복원에 성공했지만,
실제 배포처럼 `Korean_Wansung_CS_AS` 를 준 새 서버는 2분 넘게 접속을 받지 않았다. 원인은 찾지 못했다.
bluesky 앱은 postgres 와 mariadb 를, SonarQube 는 postgres 를 쓴다. mssql 을 쓰는 앱은 없으니 mssql 은 나중에 해도 된다.

**2026-12-21 이전의 postgres 백업은 쓰지 않는다.** 접속 정보가 옛 암호화 키로 되어 있어 앱이 `Cannot decrypt` 로 뜨지 않는다.
꼭 써야 하면, 복원한 뒤 git 이력의 재암호화 절차 3 · 3-2 를 한다: `git show e62c8fa:docs/runbooks/bluesky-crypto-secret.md`

### 6. gitea 토큰을 다시 만든다 (사람이 한다)

`buildinfo-gitea.md` 의 1(계정과 토큰)과 2(Jenkins credential)를 한다.
credential 은 새로 만들지 말고 있던 것의 비밀번호만 새 토큰으로 바꾼다. ID 가 그대로라 3(job)은 할 필요가 없다.
4(seed)도 건너뛴다. 7단계의 빌드가 repo 를 만든다.

### 7. 라이브러리와 이미지를 다시 빌드한다

Jenkins 에서 `<이름> ci develop` 을 아래 순서로 **하나씩** 실행한다. 앞의 것이 끝난 뒤 다음을 시작한다.

1. `bluesky-boot-devcheck`
2. `bluesky-boot-crypto`
3. `bluesky-boot-connectioninfo`
4. `bluesky-boot`
5. `bluesky-cloud`
6. `bluesky-project`

- 빌드가 끝나면 뒤의 job 이 저절로 이어서 돈다. 이때 아직 없는 jar 때문에 실패하는 것은 괜찮다. 대기열이 빈 뒤에 다음 순서를 직접 실행한다.
- CI job 은 SonarQube 검사가 끝나기를 기다린다. SonarQube 가 떠 있어야 하고, Jenkins executor 는 3개 이상이어야 한다.
  2개면 CI 두 개가 칸을 다 차지하고 서로 기다리다 멈춘다(Jenkins 관리 → Nodes → Built-In Node → 설정). 이 값은 `jenkins-home` 에 있어 초기화해도 남는다.

### 8. 확인한다

```sh
kubectl get pods -A | grep -vE "Running|Completed"      # 머리글만 나와야 한다
kubectl -n argocd get applications                      # 모두 Synced, Healthy
for d in $(kubectl get deploy -n default -o name); do
  echo "$d $(kubectl logs -n default $d | grep -cE 'Cannot decrypt|bad padding')"   # 모두 0
done
```

`https://gate.web.bluesky.local` 에서 게시판과 가계부를 열어 데이터가 보이는지 본다.

## 로컬에서 앱을 띄울 때

암호화 키를 config server 에서 읽으므로 JVM 옵션이 필요하다. 없으면 `{text}` 값이 풀리지 않는다.

```
-Dbluesky-boot.crypto.config=http://localhost:30101/master/bluesky-boot-crypto-default.properties
```

이 값은 config DB 의 `bluesky-boot-crypto` 행이라 postgres 복원으로 함께 돌아온다.
