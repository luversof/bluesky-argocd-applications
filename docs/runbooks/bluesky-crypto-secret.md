# bluesky-boot-crypto 키를 PC마다 준비한다 (PC마다 한 번)

bluesky-boot-crypto 4.2.0-SNAPSHOT(2026-12-21)부터 코드에 기본 키가 없다. 앱은 키를 두 곳에서 읽는다.

| 실행 위치 | 키를 읽는 곳 |
| --- | --- |
| k8s | Secret `bluesky-crypto`(namespace `default`)를 `/etc/bluesky-crypto` 에 키별 파일로 마운트한 디렉터리. `bluesky-project/templates/deployment.yaml` 이 모든 앱에 넣는다 |
| 로컬 | config server 의 `http://localhost:30101/master/bluesky-boot-crypto-default.properties`. config DB 의 `bluesky-boot-crypto` 애플리케이션 행이다 |

두 PC는 **같은 키**를 쓴다. 한 PC에서 암호화한 `{text}` 값을 다른 PC에 옮겨도 풀리게 하기 위해서다.
원본은 2026-12-21 에 work PC 에서 만든 Secret 이다.

**이 repo 는 공개다. 키 값을 이 문서나 repo 의 어떤 파일에도 적지 않는다.** 아래 스크립트는 값을 출력하지 않는다.

**1 을 하기 전의 PC 는 bluesky 앱의 새 pod 가 `ContainerCreating` 에 멈춘다**(Secret 이 없어서). 떠 있는 pod 는 그대로다.

## 1. Secret 복사

키가 이미 있는 PC 에서 내보낸다. 파일에 키가 들어 있으니 옮긴 뒤 양쪽에서 지운다.

```powershell
kubectl get secret bluesky-crypto -n default -o yaml > bluesky-crypto.yaml
```

옮긴 PC 에서 `metadata` 아래 `uid`, `resourceVersion`, `creationTimestamp` 줄을 지우고 적용한다.

```powershell
kubectl apply -f bluesky-crypto.yaml
kubectl describe secret bluesky-crypto -n default   # 키 이름과 바이트 수만 보인다
Remove-Item bluesky-crypto.yaml
```

키는 `bluesky-boot.crypto.text.password`, `bluesky-boot.crypto.text.salt` 두 개다.

## 2. config DB 에 같은 키를 넣는다 (로컬 실행용)

Secret 값을 config server `/encrypt` 로 `{cipher}` 로 만들어 `config_property` 에 넣는다.
`config_property_history` 에도 남긴다. config server(`localhost:30101`)와 postgres pod 가 떠 있어야 한다.

```python
# register_crypto_key.py — python -X utf8 register_crypto_key.py
import base64, json, subprocess, urllib.request

def kubectl(*args, **kw):
    return subprocess.run(["kubectl", *args], capture_output=True, text=True, check=True, **kw).stdout

sec = {k: base64.b64decode(v).decode() for k, v in json.loads(kubectl("get", "secret", "bluesky-crypto", "-n", "default", "-o", "json"))["data"].items()}

def cipher(value):
    req = urllib.request.Request("http://localhost:30101/encrypt", data=value.encode(), headers={"Content-Type": "text/plain"}, method="POST")
    return "{cipher}" + urllib.request.urlopen(req, timeout=10).read().decode()

where = "application='bluesky-boot-crypto' and profile is null and label='master'"
history = "insert into config_property_history(application,profile,label,property_key,before_value,after_value,published_at,published_by)"
sql = ["begin;",
       f"{history} select application,profile,label,property_key,property_value,null,now(),'runbook' from config_property where {where};",
       f"delete from config_property where {where};"]
for key, value in sec.items():
    v = cipher(value)
    sql.append(f"insert into config_property(application,profile,label,property_key,property_value) values ('bluesky-boot-crypto',null,'master','{key}',$${v}$$);")
    sql.append(f"{history} values ('bluesky-boot-crypto',null,'master','{key}',null,$${v}$$,now(),'runbook');")
sql.append("commit;")

pod = next(p for p in kubectl("get", "pod", "-n", "opensource", "-o", "name").split() if "postgres-19-deployment" in p)
kubectl("exec", "-i", "-n", "opensource", pod, "--", "sh", "-c", 'psql -U "$POSTGRES_USER" -d spring_config -v ON_ERROR_STOP=1 -q', input="\n".join(sql))

body = urllib.request.urlopen("http://localhost:30101/master/bluesky-boot-crypto-default.properties", timeout=10).read().decode()
served = dict(line.split(": ", 1) for line in body.splitlines() if line.startswith("bluesky-boot.crypto."))
print("config server == Secret:", served == sec)
```

`config server == Secret: True` 가 나와야 한다.

## 3. 옛 기본 키로 만든 `{text}` 값을 다시 암호화한다

옛 기본 키(`pass` / `076e1bf7569c999e`, 코드에서 지웠지만 git 이력에 공개)로 만든 값이 그 PC 의 config DB 에 남아 있다.
2026-12-21 work PC 에서는 `application` 애플리케이션 k8sdev·localdev 의 connection-info username·password 12개였다.

옛 키로 풀고 Secret 의 새 키로 다시 암호화한다. 평문은 Java 프로세스 밖으로 나오지 않는다.
각 UPDATE 는 기존 값이 그대로일 때만 바꾸고, 바뀐 행 수가 읽은 행 수와 다르면 커밋하지 않는다.

`Reencrypt.java` 를 같은 폴더에 둔다.

```java
// Reencrypt.java — stdin "profile<TAB>key<TAB>{text}옛암호문" 을 받아 "profile<TAB>key<TAB>{text}새암호문" 을 쓴다
import java.io.*;
import java.nio.charset.StandardCharsets;
import org.springframework.security.crypto.encrypt.Encryptors;

public class Reencrypt {
  public static void main(String[] args) throws Exception {
    var oldKey = Encryptors.text("pass", "076e1bf7569c999e");
    var newKey = Encryptors.text(System.getenv("NEW_PASSWORD"), System.getenv("NEW_SALT"));
    var in = new BufferedReader(new InputStreamReader(System.in, StandardCharsets.UTF_8));
    for (String line; (line = in.readLine()) != null; ) {
      var p = line.split("\t", 3);
      var plain = oldKey.decrypt(p[2].substring("{text}".length()));
      var next = newKey.encrypt(plain);
      if (!plain.equals(newKey.decrypt(next))) throw new IllegalStateException("round trip failed: " + p[1]);
      System.out.println(p[0] + "\t" + p[1] + "\t{text}" + next);
    }
  }
}
```

```python
# reencrypt_text_values.py — python -X utf8 reencrypt_text_values.py
import base64, glob, json, os, subprocess

def kubectl(*args, **kw):
    return subprocess.run(["kubectl", *args], capture_output=True, text=True, check=True, **kw).stdout

pod = next(p for p in kubectl("get", "pod", "-n", "opensource", "-o", "name").split() if "postgres-19-deployment" in p)
def psql(sql=None, stdin=None):
    cmd = 'psql -U "$POSTGRES_USER" -d spring_config -v ON_ERROR_STOP=1 -q -At -F "\t"' + (f' -c "{sql}"' if sql else "")
    return kubectl("exec", "-i", "-n", "opensource", pod, "--", "sh", "-c", cmd, input=stdin)

rows = [l.split("\t") for l in psql("select coalesce(profile,''), property_key, property_value from config_property "
                                    "where application='application' and label='master' and property_value like '{text}%' order by 1,2").splitlines()]
print("rows:", len(rows))

sec = {k: base64.b64decode(v).decode() for k, v in json.loads(kubectl("get", "secret", "bluesky-crypto", "-n", "default", "-o", "json"))["data"].items()}
jar = sorted(glob.glob(os.path.expanduser("~/.m2/repository/org/springframework/security/spring-security-crypto/*/spring-security-crypto-*.jar")))[-1]
env = dict(os.environ, NEW_PASSWORD=sec["bluesky-boot.crypto.text.password"], NEW_SALT=sec["bluesky-boot.crypto.text.salt"])
out = subprocess.run(["java", "-cp", jar, "Reencrypt.java"], input="".join(f"{a}\t{b}\t{c}\n" for a, b, c in rows).encode(),
                     capture_output=True, env=env, check=True).stdout.decode().splitlines()
new = [l.split("\t") for l in out]
assert len(new) == len(rows)

old = {(a, b): c for a, b, c in rows}
history = "insert into config_property_history(application,profile,label,property_key,before_value,after_value,published_at,published_by)"
sql = ["begin;"]
for profile, key, value in new:
    prof = f"'{profile}'" if profile else "null"
    match = f"profile='{profile}'" if profile else "profile is null"
    sql.append(f"update config_property set property_value=$${value}$$ where application='application' and {match} and label='master' "
               f"and property_key='{key}' and property_value=$${old[(profile, key)]}$$;")
    sql.append(f"{history} values ('application',{prof},'master','{key}',$${old[(profile, key)]}$$,$${value}$$,now(),'runbook');")
values = ",".join(f"$${v}$$" for _, _, v in new)
sql.append(f"do $chk$ begin if (select count(*) from config_property where property_value in ({values})) <> {len(new)} "
           f"then raise exception 'updated row count mismatch'; end if; end $chk$;")
sql.append("commit;")
psql(stdin="\n".join(sql))
print("re-encrypted:", len(new))
```

- `rows: 0` 이면 할 일이 없다.
- 옛 키로 풀리지 않는 값이 있으면 Java 가 `BadPaddingException` 으로 멈추고 아무것도 바꾸지 않는다.
- 되돌리려면 `config_property_history` 의 `published_by='runbook'` 행의 `before_value` 를 다시 넣는다.

### 3-2. connection-info DB 의 `DataSourceConnectionConfig` 도 다시 암호화한다

connection-info 는 config 값과 별도로, 각 DB 접속 정보를 postgres `connection_info_k8sdev`·`connection_info_localdev` 의
`"DataSourceConnectionConfig"` 테이블에서 읽어 username·password 를 복호화한다(`HikariDataSourceConnectionInfoLoader`).
이걸 빠뜨리면 새 이미지 pod 가 `ConnectionInfoRegistry` 에서 `Unable to invoke Cipher due to bad padding` 으로 뜨지 않는다.
2026-12-21 work PC 는 DB마다 16행(username·password 모두 `{text}`)이었다. mariadb·mssql 에는 이 테이블이 없었다.

같은 `Reencrypt.java` 를 쓴다. DB마다 `"DataSourceConnectionConfig_bak_<날짜>"` 백업 테이블을 만들고 같은 트랜잭션에서 바꾼다.

```python
# reencrypt_connection_info.py — python -X utf8 reencrypt_connection_info.py
import base64, glob, json, os, subprocess

def kubectl(*args, **kw):
    return subprocess.run(["kubectl", *args], capture_output=True, text=True, check=True, **kw).stdout

pod = next(p for p in kubectl("get", "pod", "-n", "opensource", "-o", "name").split() if "postgres-19-deployment" in p)
def psql(db, sql=None, stdin=None):
    cmd = f'psql -U "$POSTGRES_USER" -d {db} -v ON_ERROR_STOP=1 -q -At -F "\t"' + (f" -c '{sql}'" if sql else "")
    return kubectl("exec", "-i", "-n", "opensource", pod, "--", "sh", "-c", cmd, input=stdin)

sec = {k: base64.b64decode(v).decode() for k, v in json.loads(kubectl("get", "secret", "bluesky-crypto", "-n", "default", "-o", "json"))["data"].items()}
jar = sorted(j for j in glob.glob(os.path.expanduser("~/.m2/repository/org/springframework/security/spring-security-crypto/*/spring-security-crypto-*.jar")) if "sources" not in j)[-1]
env = dict(os.environ, NEW_PASSWORD=sec["bluesky-boot.crypto.text.password"], NEW_SALT=sec["bluesky-boot.crypto.text.salt"])

for db in ["connection_info_k8sdev", "connection_info_localdev"]:
    rows = [l.split("\t") for l in psql(db, 'select connection, username, password from "DataSourceConnectionConfig" order by 1').splitlines()]
    lines = [f"{col}\t{conn}\t{v}\n" for conn, user, pw in rows for col, v in (("username", user), ("password", pw)) if v.startswith("{text}")]
    out = subprocess.run(["java", "-cp", jar, "Reencrypt.java"], input="".join(lines).encode(), capture_output=True, env=env, check=True)
    new = {(conn, col): v for col, conn, v in (l.split("\t") for l in out.stdout.decode().splitlines())}
    assert len(new) == 2 * len(rows), "username/password 중 {text} 가 아닌 값이 있다. 직접 확인할 것"
    sql = ["begin;", 'create table "DataSourceConnectionConfig_bak_20261221" as select * from "DataSourceConnectionConfig";']
    for conn, user, pw in rows:
        sql.append(f'update "DataSourceConnectionConfig" set username=$${new[(conn, "username")]}$$, password=$${new[(conn, "password")]}$$ '
                   f"where connection=$${conn}$$ and username=$${user}$$ and password=$${pw}$$;")
    vals = ",".join(f"$${v}$$" for (conn, col), v in new.items() if col == "password")
    sql.append(f'do $chk$ begin if (select count(*) from "DataSourceConnectionConfig" where password in ({vals})) <> {len(rows)} '
               "then raise exception 'updated row count mismatch'; end if; end $chk$;")
    sql.append("commit;")
    psql(db, stdin="\n".join(sql))
    print(db, "re-encrypted rows:", len(rows))
```

- 백업 테이블 이름의 날짜는 실행한 날로 바꾼다(이미 있으면 `create table` 이 실패하고 아무것도 바꾸지 않는다).
- 되돌리려면 백업 테이블의 username·password 를 다시 넣는다. 확인이 끝나면 백업 테이블은 지운다(옛 키 암호문이라 의미 없음).

## 4. 새 라이브러리로 이미지를 다시 빌드한다

Jenkins `bluesky-boot-crypto/bluesky-boot-crypto ci develop` 을 **다른 잡이 돌지 않을 때 혼자** 실행한다(push 로는 시작되지 않는다).
downstream 으로 bluesky-boot · connectioninfo · cloud · project CI 와 manifest 잡이 이어지고 ArgoCD 가 새 이미지로 sync 한다.
잡끼리 `.m2` 를 함께 써서, 동시에 돌면 옛 SNAPSHOT 이 이미지에 들어갈 수 있다.

순서가 섞여도 서비스는 멈추지 않는다. replicas 1 · `maxUnavailable 25%`(0으로 내림)라 새 pod 가 Ready 가 되기 전에는 기존 pod 를 내리지 않는다.
- 3 을 마친 뒤 옛 이미지 pod 가 다시 뜨면 `Cannot decrypt` 로 CrashLoop 한다. 기존 pod 는 계속 떠 있고, 4 가 끝나면 교체된다.
- 그러니 3·4 사이에 기존 pod 를 지우지 않는다. 옛 이미지로 다시 떠서 실패하고, 새 이미지 pod 가 Ready 가 될 때까지 서비스가 멈춘다.
  다시 띄울 일이 있으면 CrashLoop 인 pod 만 이름으로 지운다(`-l app=...` 처럼 label 로 지우면 기존 pod 까지 지워진다).

## 5. 확인

```powershell
kubectl get pods -n default                                           # 모든 bluesky pod Ready
kubectl logs -n default deploy/bluesky-api-board-deployment | Select-String "Cannot decrypt|is not set"   # 아무것도 없어야 한다
kubectl exec -n default deploy/bluesky-api-board-deployment -- ls -a /etc/bluesky-crypto              # ..data 와 키 파일 2개
```

## 로컬 실행

JVM 인자에 설정 위치를 더한다. 없으면 `{text}` 값이 풀리지 않는다(WARN `bluesky-boot.crypto.config ... is not set`).

```
-Dbluesky-boot.crypto.config=http://localhost:30101/master/bluesky-boot-crypto-default.properties
```
