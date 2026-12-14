# omp-openviking

[OpenViking](https://github.com/volcengine/OpenViking)의 공식 pi 확장(`examples/pi-coding-agent-extension`)에 oh-my-pi(OMP)용 패치를 적용해 어느 머신에든 같은 방식으로 설치하는 저장소.

## 왜 필요한가

- OMP는 pi에서 갈라져 나왔지만 OpenViking의 공식 호스트가 아니다. 업스트림 확장을 그대로 OMP에 올리면 아래 5가지가 어긋난다. 관련 논의: OpenViking issue [#5379](https://github.com/volcengine/OpenViking/issues/5379).
- 공식 pi 연동 문서: <https://docs.openviking.ai/en/agent-integrations/11-pi>
- 이 저장소는 업스트림 소스를 복사해 두지 않는다. `upstream.env`의 커밋을 가져와 `patches/omp-compat.patch`만 적용한다.

## 패치 내용 (`patches/omp-compat.patch`)

| # | 파일 | 문제와 수정 |
|---|------|-------------|
| 1 | `index.ts`, `lib/seal-adapter.mjs` | OMP는 `before_agent_start`의 `systemPrompt`를 **블록 배열**로 넘긴다. 업스트림은 문자열 이어붙이기라 배열이 한 문자열로 합쳐져 Anthropic 프롬프트 캐시 경계가 깨진다. `appendSystemPrompt()`가 배열이면 `[...prompt, 추가분]`, 문자열이면 기존 방식으로 붙인다. |
| 2 | `index.ts` `start()` | OMP는 모든 task/eval 서브에이전트에 확장을 다시 바인딩한다. `ctx.agent.kind === "sub"`이면 bypass해서 서브에이전트가 캡처·recall하지 않게 한다(공식 기준선과 동일). |
| 3 | `index.ts` `context` | OMP에는 `sessionManager.buildContextEntries()`가 없어 recall ledger의 메시지 id가 풀리지 않았다. OMP는 `context` 훅을 새 사용자 메시지를 저장하기 **전에** 실행하므로 `getBranch()`로는 첫 요청에서 그 메시지를 찾을 수 없다. `resolveContextMessageIds()`가 `buildContextEntries()`가 없을 때 메시지 자신의 `timestamp`를 id(`ts:<timestamp>`)로 쓴다(저장 전후·재개 후에도 동일). ledger 키에는 내용 sha256이 더해지므로, 잘못 재생되려면 timestamp(ms)와 내용이 모두 같아야 한다. |
| 4 | `index.ts` `tool_result` | OMP는 `openviking_*` 도구를 셸 명령으로 노출한다. `bash` 명령이 `openviking_`로 시작하면 "viking:// 대신 도구를 쓰라"는 안내를 붙이지 않는다. |
| 5 | `host.mjs` | `session_shutdown` 예산을 3000ms → 1800ms. OMP는 2초만 준다. |

새 코드는 `lib/omp-compat.mjs`, 테스트는 `tests/omp-compat.test.mjs`(패치에 포함, 업스트림 테스트 스위트와 함께 실행됨).

## 설치

필요: git, node ≥ 22.19, npm, tar, 업스트림(GitHub) 접근을 위한 네트워크. `omp`가 없으면 스킬 경로 등록만 건너뛴다. 검증한 OMP 버전은 19.5.0이고, 설치기는 `omp config list --scope=global --json` 출력 형식에 의존한다(OMP가 바뀌면 이 부분부터 확인).

```bash
./install.sh --dry-run   # 할 일만 출력
./install.sh --test      # 업스트림 테스트까지 돌리고 설치 (권장; 같은 빌드가 설치돼 있어도 항상 다시 빌드·테스트)
./install.sh             # 설치만
./install.sh --force     # 테스트 없이, 이미 같은 빌드가 설치돼 있어도 다시 설치
```

동작: 업스트림을 `${XDG_CACHE_HOME:-~/.cache}/omp-openviking/OpenViking`에 sparse로 가져와 고정 커밋으로 맞추고 → `sync.mjs`로 `shared/`·`skills/` 생성 → 패치 적용 → 임시 디렉터리에서 `npm ci --omit=dev --ignore-scripts` → `${PI_CODING_AGENT_DIR:-~/.omp/agent}/extensions/openviking`로 교체한다. 기존 설치본은 `~/.openviking/backup-<시각>/openviking`으로 옮기고, 이 도구가 만든 백업은 최신 3개만 남긴다. 설치본의 `INSTALLED_FROM`에 이 저장소 커밋, 업스트림 sha, 시각이 기록된다. 다시 실행해도 안전하다(멱등): `INSTALLED_FROM`이 이 저장소의 현재 커밋 및 `upstream.env`의 sha와 같으면(작업 트리에 미커밋 변경이 없을 때) 빌드·백업 없이 스킬 경로만 확인하고 끝난다. `--force` 또는 `--test`를 주면 항상 다시 빌드한다(백업도 새로 만든다).

OMP는 `extensions/` 아래 한 단계 하위 디렉터리를 전부 로드하고 `resources_discover`를 호출하지 않는다. 그래서 번들 스킬 5개는 `omp config`의 `skills.customDirectories`에 설치기가 병합해 넣는다(기존 항목은 유지).

환경변수: `PI_CODING_AGENT_DIR`(에이전트 디렉터리), `OMP_OPENVIKING_HOME`(백업·비활성 보관 위치, 기본 `~/.openviking`), `OMP_OPENVIKING_CACHE`(업스트림 캐시), `OMP_OPENVIKING_SKIP_OMP_CONFIG=1`(`omp config`를 건드리지 않음). 캐시는 실행할 때마다 `git clean -fdx`와 강제 checkout으로 초기화되므로 `OMP_OPENVIKING_CACHE`를 작업 중인 클론에 지정하면 안 된다.

## 알려진 동작과 한계

- **서브에이전트**: task 서브에이전트와 `/tan` 클론에서는 OpenViking 도구·프로필·recall이 없다(공식 기준선처럼 의도된 동작, 패치 2번). 다만 업스트림의 `viking://` 가드는 서브에이전트에서도 동작해 없는 도구를 쓰라고 안내할 수 있다.
- OMP의 `before_agent_start` 이벤트에는 `messageType`이 없다. 업스트림은 `messageType === "custom"`으로 커스텀 실행을 구분하므로 OMP에서는 이 구분이 일어나지 않는다.
- 패치 4번의 예외는 bash 명령의 **시작**만 본다(`openviking_…`로 시작해야 한다). 파이프나 `&&` 뒤에 나오는 호출은 예외가 아니다.

## 제거

```bash
./uninstall.sh            # ~/.openviking/disabled/<시각>/openviking 로 이동
./uninstall.sh --purge    # 삭제
```

비활성 복사본은 `extensions/` 밖에 있어야 한다(이름만 바꾸면 OMP가 계속 로드한다). `skills.customDirectories`에서 스킬 경로도 제거한다. `~/.openviking/ovcli.conf`는 건드리지 않는다.

## 업스트림 갱신

```bash
scripts/update-upstream.sh <sha|branch|tag>
```

새 커밋을 가져와 패치를 3-way로 적용하고, 업스트림 테스트 전체를 돌려 통과하면 `upstream.env`와 패치를 다시 쓴다. 실패하면 두 파일은 그대로 두고 이유를 출력한다. 성공 후 `git diff`를 검토하고 커밋한 뒤 `./install.sh --test`.

## 자격 증명 (`~/.openviking/ovcli.conf`)

설치기는 이 파일을 만들거나 덮어쓰지 않는다. 없으면 설치 마지막에 안내가 나온다:

```bash
node ~/.omp/agent/extensions/openviking/scripts/setup.mjs
```

`url`, `api_key`와 선택적 `plugin.pi.*` 설정이 들어간다. API 키는 출력·커밋하지 않는다.

### 서버 호환용 임시 설정

서버가 구버전이면 `plugin.pi`에 아래를 둔다(이 Mac은 서버 v0.4.22 기준).

```json
{ "plugin": { "pi": { "autoCapture": false, "recallEventsDecayProtection": "off" } } }
```

- `recallEventsDecayProtection: "off"` — 확장은 기본(`30d`)으로 recall 요청에 `events_time_decay_protection`을 보낸다. 이 필드를 받지 않는 서버에서는 `"off"`로 그 필드를 빼야 한다. 필드를 받는 서버 버전은 확인하지 못했다. 서버를 올린 뒤 설정을 지우고 recall이 되는지 확인한다.
- `autoCapture: false` — 턴 종료 시 세션 자동 캡처를 끈다. 서버 호환 확인 전까지만 쓰고, 서버를 올린 뒤 제거(기본 `true`)한다.

## 진단 (doctor)

```bash
PI_CODING_AGENT_DIR=~/.omp/agent node ~/.omp/agent/extensions/openviking/scripts/ov-memory-doctor.mjs
```

`PI_CODING_AGENT_DIR`이 없으면 pi의 경로(`~/.pi/agent`)를 검사한다. 위처럼 지정하면 OMP 설치본을 검사하는 것을 확인했다.

## 새 머신 검증 체크리스트

1. `node -v`(≥ 22.19), `git --version`, `omp --version`
2. `./install.sh --test` — 실패 0이어야 한다(일부 skip은 정상).
3. `cat ~/.omp/agent/extensions/openviking/INSTALLED_FROM` — 의도한 업스트림 sha인지.
4. 설치본에 `index.ts`, `shared/`, `skills/`(5개), `node_modules/`가 있는지.
5. `omp config get skills.customDirectories`에 `…/extensions/openviking/skills`가 있는지.
6. `ovcli.conf`가 있고 위 doctor가 모두 ✓인지.
7. omp를 새로 띄워 `/viking`으로 세션과 도구 수 확인, 서브에이전트(task)를 하나 돌려 새 OpenViking 세션이 생기지 않는지 확인.

## 라이선스

업스트림 확장은 Apache-2.0이다. 이 저장소(스크립트와 패치)도 Apache-2.0을 따른다. `LICENSE`는 업스트림 `examples/LICENSE`의 복사본이다.
