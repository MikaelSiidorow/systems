# Edits to T3's built server bundle, applied by apply-patches.mjs. Each find
# regex must match once across the bundle. Use JS replacement strings to
# reuse minified locals. An optional requires regex must match once in the
# same file. Drop a patch once upstream ships its fix.
let
  id = ''[a-zA-Z_$][\w$]*'';
  # The current Effect span as a W3C traceparent, or undefined outside a span.
  spanTrace = "t3pCurrentSpan.pipe(t3pMap((span) => ({ traceparent: `00-\${span.traceId}-\${span.spanId}-\${span.sampled ? \"01\" : \"00\"}` })), t3pOrElseSucceed(() => void 0))";
  traceEnv = "(yield* ${spanTrace}.pipe(t3pMap((trace) => trace === void 0 ? {} : { TRACEPARENT: trace.traceparent })))";
in
{
  # Effect exports the patches call, as local name = "module:export". The
  # bundle renames these between releases, so the script resolves each from
  # the Effect chunk and imports it into every file that uses it.
  helpers = {
    t3pLayerSucceed = "Layer.js:succeed";
    t3pVoid = "Effect.js:void_";
    t3pMap = "Effect.js:map";
    t3pOrElseSucceed = "Effect.js:orElseSucceed";
    t3pCurrentSpan = "Effect.js:currentSpan";
    t3pAnnotateCurrentSpan = "Effect.js:annotateCurrentSpan";
    t3pFnUntraced = "Effect.js:fnUntraced";
    t3pDays = "Duration.js:days";
    t3pAdd = "DateTime.js:add";
  };

  patches = [
    # Temporary workaround for systems#565 and pingdotgg/t3code#59725.
    # Only tag a live Codex rejection with no reported allowance windows.
    # reconcileQuota replaces the object when a window confirms the hold.
    {
      why = "Remember which model hit an unconfirmed Codex limit.";
      find = ''(`DelegateLaunches\.observe`\)\(function\*\((?<instance>${id}),(?<item>${id}),(?<context>${id})\)\{.{0,800}?(?<source>${id})=${id}\.get\(\k<instance>\)\?\?\(yield\*(?<lookup>${id})\(\k<instance>\)\),.{0,200}?,(?<account>${id})=accountFor\(${id}\);.{0,1000}?)(?<hold>${id})=(?<reports>${id})\?reconcileQuota\((?<raw>${id}),\k<reports>,(?<now>${id})\):\k<raw>;'';
      replace = ''
        $&
        // T3 keeps the longer reset. Require fresh evidence for every model
        // that contributed to this account hold, even on equal deadlines.
        const previous = $<account>.quota;
        const active = previous?.reset > $<now>;
        const model = $<context>?.model;
        if ($<hold>?.reset && $<instance> === "codex" && model &&
            $<item>.failure?.class === "usage_limit" && !$<context>?.modelCooldown &&
            $<hold> === $<raw> && !$<reports>?.some(report => report.usageLimits?.windows.length) &&
            (!active || previous.t3pRecovery?.key === $<source>.key)) {
          const recovery = active ? previous.t3pRecovery :
            { key: $<source>.key, lookup: $<lookup>, refusals: new Map() };
          recovery.refusals.set(model, Math.max(recovery.refusals.get(model) ?? 0, $<hold>.at));
          $<hold>.t3pRecovery = recovery;
        } else if (active && $<hold>?.reset) {
          delete previous.t3pRecovery;
        }
      '';
    }
    {
      why = "Pass the completed run and its session login check to the delegate scheduler.";
      find = ''\.finish\((?<input>${id})\.attempt\.id,(?<event>${id})\.status===`completed`\)'';
      replace = ''.finish($<input>.attempt.id, $<event>.status === "completed", $<input>.run, $<input>.session.isUsageLoginCurrent)'';
    }
    {
      why = "Wake parked Codex delegates when a newer turn succeeds on that model.";
      find = ''(`DelegateLaunches\.finish`\)\(function\*\(${id},(?<success>${id}))\)(\{for\(let ${id} of (?<accounts>${id})\.values\(\)\)\{[^;]{1,400};[^;]{1,400}yield\*(?<signal>${id});return\}\})'';
      replace = ''
        $1, t3pRun, t3pLoginCurrent)$3
        if ($<success> && t3pRun?.providerInstanceId === "codex") {
          for (const account of $<accounts>.values()) {
            const hold = account.quota;
            const recovery = hold?.t3pRecovery;
            const model = t3pRun.modelSelection.model;
            if (!recovery?.refusals.has(model)) continue;
            const { key } = yield* recovery.lookup("codex");
            if (t3pLoginCurrent?.(hold.auth) === false ||
                key !== recovery.key || $<accounts>.get(key) !== account ||
                account.quota?.t3pRecovery !== recovery ||
                !(t3pRun.requestedAt.epochMilliseconds > recovery.refusals.get(model))) continue;
            recovery.refusals.delete(model);
            if (!recovery.refusals.size) {
              delete account.quota;
              yield* $<signal>;
            }
          }
        }
      '';
    }

    {
      why = "Swap the PostHog-backed AnalyticsService for a no-op, like the layerTest 0.1.6 removed.";
      find = ''(?<![\w$])${id}\(AnalyticsService,${id}\)'';
      replace = "t3pLayerSucceed(AnalyticsService, AnalyticsService.of({ record: () => t3pVoid, flush: t3pVoid, recordOwners: () => t3pVoid }))";
    }
    {
      why = "One trace per provider turn instead of one per server lifetime (pingdotgg/t3code#31694).";
      find = ''`ProviderTurnStartService\.start`\)\(function\*\((?<input>${id})\)\{'';
      replace = ''`ProviderTurnStartService.start`, { root: true })(function*($<input>){ yield* t3pAnnotateCurrentSpan({ "orchestration_v2.thread_id": $<input>.threadId, "orchestration_v2.run_id": $<input>.runId });'';
    }
    {
      # T3 reuses one Claude process per thread, which reads TRACEPARENT once,
      # so later turns in a thread stay under the first turn's span.
      why = "Parent Claude sessions to the turn span (pingdotgg/t3code#31694).";
      find = ''\[${id}\]:${id}\.threadId,(?=CLAUDE_CODE_TASK_LIST_ID:)'';
      replace = "$&...${traceEnv},";
    }
    {
      # Antigravity's ACP process also lives for the whole thread, so as with
      # Claude its hooks parent every turn to the first turn's span.
      why = "Give Antigravity the turn span its OTel hook reads; T3 passes it the thread ID but not the trace.";
      find = ''(profileMcpNames:${id}\}=yield\*${id}\(${id}\.cwd,)(?<env>${id}===void 0\?${id}:\{\.\.\.${id},\.\.\.${id}\})'';
      replace = "$1{ ...($<env>), ...${traceEnv} }";
    }
    {
      why = "Parent Codex app-server turns to the turn span through the JSON-RPC envelope (pingdotgg/t3code#31694).";
      find = ''\{id:${id},method:(?<method>${id}),(?=\.\.\.${id}===void 0\?\{\}:\{params:${id}\}\}\)\.pipe\(${id}\(`CodexAppServerProtocol\.request\.enqueue`)'';
      replace = ''$&...($<method> === "turn/start" || $<method> === "turn/steer" ? yield* ${spanTrace}.pipe(t3pMap(trace => trace === void 0 ? {} : { trace })) : {}),'';
    }
    {
      # T3 picks Claude's session ID. Its own resolver follows the ID Claude
      # reported when it differs (after the open retry below).
      why = "Map each T3 thread to Claude's session.id on every turn.";
      requires = "resolveAdoptedNativeThreadId=${id}=>${id}";
      find = ''(`ClaudeAdapter\.startTurn`\)\(function\*\((?<input>${id})\)\{let ${id}=yield\*${id};${id}=${id};let ${id}=yield\*${id},(?<native>${id})=yield\*${id}\(\k<input>\.providerThread\)),'';
      replace = ''$1; yield* t3pAnnotateCurrentSpan({ "orchestration_v2.thread_id": $<input>.threadId, "claude.session_id": resolveAdoptedNativeThreadId($<native>) }); let '';
    }
    {
      # A first turn's startTurn span still has the original ID.
      why = "Record the new Claude session ID when open retries after an MCP registration timeout.";
      find = ''let (?<session>${id})=yield\*${id}\.uuidV4\(\);(?=return yield\*${id}\(\{\.\.\.(?<input>${id}),options:\{\.\.\.${id},sessionId:\k<session>\}\}\))'';
      replace = ''$&yield* t3pAnnotateCurrentSpan({ "orchestration_v2.thread_id": $<input>.threadId, "claude.session_id": $<session> });'';
    }
    {
      # Codex's shared app-server records no request field but the trace
      # context on its spans or events; its thread ID is conversation.id.
      why = "Map each T3 thread to Codex's conversation.id on every turn.";
      find = ''(`CodexAdapter\.startNativeTurn`\)\(function\*\((?<input>${id}),${id},${id}=!1\)\{let (?<native>${id})=yield\*${id}\(\k<input>\.providerThread\)),'';
      replace = ''$1; yield* t3pAnnotateCurrentSpan({ "orchestration_v2.thread_id": $<input>.threadId, "codex.conversation_id": $<native> }); let '';
    }
    # About a third of T3's spans (upstream t3code#28196). Their children parent
    # to the caller instead.
    {
      why = "Stop tracing NonBlockingSpawner.spawn, which T3 runs constantly.";
      find = ''(?<![\w$])${id}\(`NonBlockingSpawner\.spawn`\)\('';
      replace = "t3pFnUntraced(";
    }
    {
      why = "Stop tracing ClaudeAgentSdkQueryRunner.trackDescendants, which T3 runs constantly.";
      find = ''\.pipe\(${id}\(`ClaudeAgentSdkQueryRunner\.trackDescendants`\)\)'';
      replace = "";
    }
    {
      # Its annotation would otherwise land on the caller, such as a turn span.
      why = "Stop tracing processRunner.runProcessCore, which T3 runs constantly.";
      find = ''(?<![\w$])${id}\(`processRunner\.runProcessCore`\)\((function\*\(${id},(?<input>${id})\)\{)yield\*${id}\(`process\.command`,${id}\(\k<input>\.command\)\);'';
      replace = "t3pFnUntraced($1";
    }
    # Paired browsers and apps get a fixed 30-day session; only linked
    # environments and DPoP clients renew theirs. Make 30-day-or-longer
    # sessions slide like linked environments: the stored row holds the
    # deadline instead of the token's exp, and each use pushes it out to its
    # original length again, at most once a day. Shorter sessions (`t3 auth
    # session issue --ttl 1h`) keep their fixed expiry.
    {
      why = "Let long sessions keep their deadline in the session row, not the token.";
      find = ''let (?<rowDeadline>${id})=(?<claims>${id})\.plk===1,(?=${id}=yield\*${id}\.getById\(\{sessionId:\k<claims>\.sid\})'';
      replace = ''
        const t3pSlideMillis = $<claims>.plk !== 1 && $<claims>.rnw !== 1 && $<claims>.jkt === void 0 && $<claims>.exp - $<claims>.iat >= 2592000000 ? $<claims>.exp - $<claims>.iat : void 0;
        let t3pSlid, $<rowDeadline> = $<claims>.plk === 1 || t3pSlideMillis !== void 0,
      '';
    }
    {
      why = "Extend a long session on use, at most once a day.";
      find = ''expiresAt:(?=${id}\?${id}\.value\.expiresAt:${id}\.value,subject:${id}\.sub)'';
      replace = ''$&t3pSlid?._tag === "Some" ? t3pSlid.value : '';
    }
    {
      # Only evaluate extend in verify's success branch, after both expiry
      # checks. Its binding follows verify in the same declaration.
      why = "Compute the slid deadline before verify returns.";
      find = ''observedAt:(?<now>${id})\}\):(?<result>\{sessionId:(?<claims>${id})\.sid,token:${id},[^;]*?\})(?=:yield\*new SessionTokenRevokedError\(\{sessionId:\k<claims>\.sid,revokedAt:${id}\.value\.revokedAt\}\)\}\),(?<extend>${id})=${id}\(`SessionStore\.extend`\))'';
      replace = "observedAt:$<now>}):(t3pSlid = t3pSlideMillis === void 0 ? void 0 : yield* $<extend>($<claims>.sid, t3pAdd($<now>, { milliseconds: t3pSlideMillis }), t3pDays(1)), $<result>)";
    }
    {
      # The browser drops its cookie at the cookie's own expiry, so re-send
      # it with the slid deadline whenever the app checks its session.
      why = "Refresh the browser's session cookie expiry, not only legacy cookies'.";
      find = ''(?<![\w$])(?<credential>${id})\?\.source===`legacy-cookie`(?=&&${id}\.authenticated)'';
      replace = ''($& || $<credential>?.source === "cookie")'';
    }
    {
      why = "Wake PR watches for new comments, not edits; review bots rewrite their summaries in place (pingdotgg/t3code#36046).";
      find = ''activeAt=(?<remark>${id})=>\k<remark>\.editedAt\?\?\k<remark>\.createdAt'';
      replace = "activeAt=$<remark>=>$<remark>.createdAt";
    }
  ];
}
