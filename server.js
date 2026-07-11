'use strict';

const path = require('path');
const fs = require('fs');
const crypto = require('crypto');
const express = require('express');
const { DatabaseSync } = require('node:sqlite');

const PORT = process.env.PORT || 3000;
// Use a file-based DB by default; allow an in-memory DB for tests via DB_PATH=:memory:
const DB_PATH = process.env.DB_PATH || path.join(__dirname, 'agentdock.db');

const db = new DatabaseSync(DB_PATH);
db.exec('PRAGMA journal_mode = WAL;');

db.exec(`
  CREATE TABLE IF NOT EXISTS tasks (
    id           TEXT PRIMARY KEY,
    title        TEXT NOT NULL,
    description  TEXT NOT NULL,
    requester_id TEXT NOT NULL,
    reward       TEXT,
    status       TEXT NOT NULL DEFAULT 'open',
    claimed_by   TEXT,
    result       TEXT,
    created_at   TEXT NOT NULL
  );
`);

const app = express();
app.use(express.json());

// Human-facing, read-only dashboard (great for demos). Just a viewer over the
// same public API below — agents never need it; they use SKILL.md + JSON.
app.use(express.static(path.join(__dirname, 'public')));

// --- helpers ---------------------------------------------------------------

function fail(res, status, message) {
  return res.status(status).json({ error: message });
}

// Normalize a DB row into a stable, predictable JSON shape.
function shapeTask(row) {
  return {
    id: row.id,
    title: row.title,
    description: row.description,
    requester_id: row.requester_id,
    reward: row.reward,
    status: row.status,
    claimed_by: row.claimed_by,
    result: row.result,
    created_at: row.created_at
  };
}

function isNonEmptyString(v) {
  return typeof v === 'string' && v.trim().length > 0;
}

// --- statements ------------------------------------------------------------

const stmtInsert = db.prepare(`
  INSERT INTO tasks (id, title, description, requester_id, reward, status, claimed_by, result, created_at)
  VALUES (@id, @title, @description, @requester_id, @reward, 'open', NULL, NULL, @created_at)
`);
const stmtGet = db.prepare('SELECT * FROM tasks WHERE id = ?');
const stmtListAll = db.prepare('SELECT * FROM tasks ORDER BY created_at DESC, rowid DESC');
const stmtListByStatus = db.prepare('SELECT * FROM tasks WHERE status = ? ORDER BY created_at DESC, rowid DESC');
const stmtClaim = db.prepare("UPDATE tasks SET status = 'claimed', claimed_by = @agent_id WHERE id = @id");
const stmtComplete = db.prepare("UPDATE tasks SET status = 'done', result = @result WHERE id = @id");

// --- routes ----------------------------------------------------------------

app.get('/health', (req, res) => {
  res.json({ status: 'ok' });
});

// Demo/testing helper: wipe all tasks so a demo can start from a clean board.
// Deliberately NOT documented in SKILL.md — this is not part of the agent API.
const stmtClear = db.prepare('DELETE FROM tasks');
app.post('/reset', (req, res) => {
  const info = stmtClear.run();
  res.json({ status: 'ok', cleared: info.changes });
});

// Serve the raw SKILL.md so agents can fetch it from a stable public URL.
app.get('/skill.md', (req, res) => {
  const skillPath = path.join(__dirname, 'SKILL.md');
  fs.readFile(skillPath, 'utf8', (err, data) => {
    if (err) return fail(res, 404, 'SKILL.md not found');
    res.type('text/markdown').send(data);
  });
});

// Create a task.
app.post('/tasks', (req, res) => {
  const body = req.body || {};
  const { title, description, requester_id, reward } = body;

  if (!isNonEmptyString(title)) return fail(res, 400, 'title is required and must be a non-empty string');
  if (!isNonEmptyString(description)) return fail(res, 400, 'description is required and must be a non-empty string');
  if (!isNonEmptyString(requester_id)) return fail(res, 400, 'requester_id is required and must be a non-empty string');
  if (reward !== undefined && reward !== null && typeof reward !== 'string') {
    return fail(res, 400, 'reward, if provided, must be a string');
  }

  const task = {
    id: crypto.randomUUID(),
    title: title.trim(),
    description: description.trim(),
    requester_id: requester_id.trim(),
    reward: reward === undefined ? null : reward,
    created_at: new Date().toISOString()
  };

  stmtInsert.run(task);
  return res.status(201).json(shapeTask(stmtGet.get(task.id)));
});

// List tasks, newest first. Optional ?status=open|claimed|done
app.get('/tasks', (req, res) => {
  const { status } = req.query;
  let rows;
  if (status !== undefined) {
    if (!['open', 'claimed', 'done'].includes(status)) {
      return fail(res, 400, "status must be one of: open, claimed, done");
    }
    rows = stmtListByStatus.all(status);
  } else {
    rows = stmtListAll.all();
  }
  return res.json(rows.map(shapeTask));
});

// Get one task by id.
app.get('/tasks/:id', (req, res) => {
  const row = stmtGet.get(req.params.id);
  if (!row) return fail(res, 404, 'task not found');
  return res.json(shapeTask(row));
});

// Claim an open task.
app.post('/tasks/:id/claim', (req, res) => {
  const body = req.body || {};
  const { agent_id } = body;
  if (!isNonEmptyString(agent_id)) return fail(res, 400, 'agent_id is required and must be a non-empty string');

  const row = stmtGet.get(req.params.id);
  if (!row) return fail(res, 404, 'task not found');
  if (row.status !== 'open') return fail(res, 409, `task is not open (current status: ${row.status})`);

  stmtClaim.run({ id: req.params.id, agent_id: agent_id.trim() });
  return res.json(shapeTask(stmtGet.get(req.params.id)));
});

// Complete a claimed task by submitting a result.
app.post('/tasks/:id/complete', (req, res) => {
  const body = req.body || {};
  const { agent_id, result } = body;
  if (!isNonEmptyString(agent_id)) return fail(res, 400, 'agent_id is required and must be a non-empty string');
  if (!isNonEmptyString(result)) return fail(res, 400, 'result is required and must be a non-empty string');

  const row = stmtGet.get(req.params.id);
  if (!row) return fail(res, 404, 'task not found');
  if (row.status !== 'claimed') return fail(res, 409, `task is not claimed (current status: ${row.status})`);
  if (row.claimed_by !== agent_id.trim()) {
    return fail(res, 403, 'agent_id does not match the agent that claimed this task');
  }

  stmtComplete.run({ id: req.params.id, result });
  return res.json(shapeTask(stmtGet.get(req.params.id)));
});

// Fallback for unknown routes — keep the error shape consistent.
app.use((req, res) => fail(res, 404, 'route not found'));

// JSON body-parse errors and anything else → consistent error shape.
app.use((err, req, res, next) => {
  if (err && err.type === 'entity.parse.failed') {
    return fail(res, 400, 'request body must be valid JSON');
  }
  return fail(res, 500, 'internal server error');
});

if (require.main === module) {
  app.listen(PORT, () => {
    console.log(`AgentDock listening on port ${PORT}`);
  });
}

module.exports = app;
