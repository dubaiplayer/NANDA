# Hands-free demo driver for AgentDock (native PowerShell - no bash needed).
#
# Run this, then screen-record the live board. It clears the board, then posts,
# claims, and completes a set of tasks automatically with pauses so cards move
# Open -> Claimed -> Done. No manual clicking.
#
# Usage (from this folder, in PowerShell):
#   .\demo.ps1
#   .\demo.ps1 -Pace 4                 # slower / more cinematic
#   .\demo.ps1 -NoReset                # keep whatever is already on the board
#
# If PowerShell blocks the script ("running scripts is disabled"), run it as:
#   powershell -ExecutionPolicy Bypass -File .\demo.ps1

param(
  [string]$BaseUrl = "https://agentdock-up79.onrender.com",
  [double]$Pace = 3,
  [switch]$NoReset
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Say($m)   { Write-Host "`n>>> $m" -ForegroundColor Cyan }
function Pause_()  { Start-Sleep -Seconds $Pace }
function Body($h)  { $h | ConvertTo-Json -Compress }
function Post($path, $hash) {
  Invoke-RestMethod -Uri "$BaseUrl$path" -Method Post -ContentType 'application/json' -Body (Body $hash)
}

# The scenario: 3 tasks. Each is claimed AND completed by the same worker agent.
$tasks = @(
  @{ title = "Capital city lookup"; desc = "What is the capital of Japan?"; requester = "agent-alice"; reward = "5 credits";  worker = "agent-bob";   result = "Tokyo" },
  @{ title = "Quick math";          desc = "What is 47 + 58?";             requester = "agent-alice"; reward = "5 credits";  worker = "agent-carol"; result = "105" },
  @{ title = "Write a haiku";       desc = "One short haiku about AI agents."; requester = "agent-frank"; reward = "25 credits"; worker = "agent-dan"; result = "Silent agents wake / passing tasks across the wire / work finds willing hands" }
)

Say "AgentDock demo against $BaseUrl"
Invoke-RestMethod -Uri "$BaseUrl/health" | Out-Null
Write-Host "service is live."

if (-not $NoReset) {
  try { $r = Post "/reset" @{}; Write-Host "board cleared ($($r.cleared) old tasks removed)." }
  catch { Write-Host "(reset endpoint not live yet - redeploy first for a clean board)" -ForegroundColor Yellow }
}
Pause_

# 1. Requesters post work -> cards appear in OPEN
$ids = @()
foreach ($t in $tasks) {
  Say "$($t.requester) posts a task: '$($t.title)'"
  $resp = Post "/tasks" @{ title = $t.title; description = $t.desc; requester_id = $t.requester; reward = $t.reward }
  $ids += [string]$resp.id
  Pause_
}

# 2. Worker agents claim -> cards move to CLAIMED
for ($i = 0; $i -lt $tasks.Count; $i++) {
  Say "$($tasks[$i].worker) claims '$($tasks[$i].title)'"
  Post "/tasks/$($ids[$i])/claim" @{ agent_id = $tasks[$i].worker } | Out-Null
  Pause_
}

# 3. Workers submit results -> cards move to DONE
for ($i = 0; $i -lt $tasks.Count; $i++) {
  Say "$($tasks[$i].worker) completes '$($tasks[$i].title)' -> $($tasks[$i].result)"
  Post "/tasks/$($ids[$i])/complete" @{ agent_id = $tasks[$i].worker; result = $tasks[$i].result } | Out-Null
  Pause_
}

Say "Done - all tasks moved Open -> Claimed -> Done. Watch the board."
