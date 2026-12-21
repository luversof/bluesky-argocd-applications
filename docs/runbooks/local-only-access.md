# 이 PC 밖에서 클러스터에 접속하지 못하게 한다 (PC마다 한 번)

Rancher Desktop 은 80, 443 과 DB·zot 포트, NodePort 를 모든 네트워크 주소에서 받는다.
설치할 때 Windows 방화벽에 들어오는 연결을 허용하는 규칙도 만들어서, 같은 망의 다른 PC 가 접속할 수 있다.
mongo, redis, zot 은 인증이 없고 Jenkins 는 로그인 없이 모든 것을 할 수 있던 상태라 두 가지를 막는다.

1. 방화벽 규칙을 끈다. 이 PC 안에서 쓰는 것은 그대로 된다.
2. Jenkins 에 로그인을 켠다. 관리자는 `bluesky` 하나, 익명은 읽기와 빌드 실행만 한다.

**Rancher Desktop 을 다시 설치하거나 업데이트하면 1 을 다시 확인한다.** 규칙이 되살아날 수 있다.
2 는 `jenkins-home` 에 저장되므로 초기화해도 남는다.

2 와 복구 절차는 2026-12-22 에 임시 Jenkins 컨테이너에서 처음부터 끝까지 시험했다. 1 이 다른 PC 의 접속을 막는지는 시험하지 못했다.

## 1. 방화벽 규칙을 끈다 (사람이 한다)

PowerShell 을 **관리자 권한**으로 열어 실행한다.

```powershell
Disable-NetFirewallRule -DisplayName 'Rancher Desktop Networking*'
```

확인: Rancher Desktop 프로그램을 허용하는 규칙이 모두 `Enabled False` 여야 한다. 이름이 다른 규칙이 `True` 로 나오면 그것도 끈다.

```powershell
Get-NetFirewallApplicationFilter | Where-Object Program -match 'Rancher Desktop' | Get-NetFirewallRule | Format-Table DisplayName, Enabled, Direction, Action, Profile
```

같은 망의 다른 PC 에서 `Test-NetConnection <이 PC 의 IP> -Port 443` 이 `TcpTestSucceeded : False` 면 막힌 것이다.
이 PC 에서 자기 IP 로 시험하면 방화벽을 거치지 않아 늘 성공한다.

되돌릴 때는 `Disable-` 를 `Enable-` 로 바꿔 실행한다.

## 2. Jenkins 에 로그인을 켠다 (사람이 한다)

**순서를 지킨다.** 로그인되는 것을 확인하기 전에 2-3 을 하면 아무도 관리하지 못한다.
Matrix Authorization Strategy 플러그인이 있어야 한다(Jenkins 관리 > 설치된 플러그인).

### 2-1. 로그인 기능만 켠다

`https://jenkins.bluesky.local/script` (Jenkins 관리 > Script Console)에서 실행한다. 익명 권한은 아직 그대로다.

```groovy
import hudson.security.HudsonPrivateSecurityRealm
def j = jenkins.model.Jenkins.get()
if (!(j.securityRealm instanceof HudsonPrivateSecurityRealm)) {
  j.setSecurityRealm(new HudsonPrivateSecurityRealm(false))
  j.save()
}
println "realm=" + j.securityRealm.class.simpleName + " accounts=" + j.securityRealm.allUsers*.id
```

### 2-2. `bluesky` 비밀번호를 정하고 로그인한다

- 위 `accounts` 에 `bluesky` 가 있으면: `https://jenkins.bluesky.local/user/bluesky/security/` 에서 비밀번호를 바꾼다. 옛 비밀번호는 묻지 않는다
- 없으면: `https://jenkins.bluesky.local/manage/securityRealm/addUser` 에서 만든다

오른쪽 위 Sign in 으로 로그인하고, `https://jenkins.bluesky.local/whoAmI/` 에 `bluesky` 가 나오는지 본다.

### 2-3. 권한을 막는다

로그인한 채로 Script Console 에서 실행한다. `bluesky` 계정이 없으면 아무것도 바꾸지 않고 `ABORT` 를 찍는다.
비밀번호를 아는지는 검사하지 못하니 2-2 의 `whoAmI` 확인을 건너뛰지 않는다.

```groovy
import jenkins.model.Jenkins
import hudson.model.*
import hudson.security.*
import org.jenkinsci.plugins.matrixauth.*
def admin = "bluesky"
def j = Jenkins.get()
if (!(j.securityRealm instanceof HudsonPrivateSecurityRealm) || j.securityRealm.getUser(admin) == null) {
  println "ABORT: no ${admin} account, nothing changed"
  return
}
def s = new GlobalMatrixAuthorizationStrategy()
s.add(Jenkins.ADMINISTER, new PermissionEntry(AuthorizationType.USER, admin))
[Jenkins.READ, Item.READ, Item.BUILD, View.READ].each {
  s.add(it, new PermissionEntry(AuthorizationType.USER, "anonymous"))
}
j.setAuthorizationStrategy(s)
j.save()
println "authz=" + j.authorizationStrategy.class.simpleName
```

익명에 빌드 실행을 남긴 것은 CI job 을 로그인 없이 API 로 실행하기 때문이다.

### 2-4. 확인한다

Git Bash 에서 로그인 없이 요청한다. 앞의 네 개는 `403`, 마지막은 `200` 이어야 한다.

```sh
for u in script manage/configureSecurity/ view/all/newJob credentials/ api/json; do
  curl -sk -o /dev/null -w "%{http_code} $u\n" "https://jenkins.bluesky.local/$u"
done
```

다음 배포 때 `ci develop` job 이 끝난 뒤 "update argocd manifest" job 이 이어서 도는지 본다.

### 로그인이 막혔을 때

보안을 끄고 다시 띄운 뒤 2-1 부터 다시 한다. 끈 동안은 누구나 모든 것을 할 수 있다.

```sh
kubectl -n opensource exec deploy/jenkins-deployment -- sh -c 'sed -i "s#<useSecurity>true#<useSecurity>false#" /var/jenkins_home/config.xml'
kubectl -n opensource rollout restart deploy/jenkins-deployment
```
