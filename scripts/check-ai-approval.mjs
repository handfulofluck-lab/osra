#!/usr/bin/env node
/**
 * May this AI release serve families? (ADR-0077, #1963; Ahmed's ruling #1986 7987767085)
 *
 * The approval file only names four review comments. This script reads them on GitHub and refuses the release unless
 * each one is what the file says. It runs before every production apply (infra/terraform/up.sh) and again on the
 * task that then runs. The engine itself never talks to GitHub.
 *
 * Usage, from the repository root of the released commit:
 *   node scripts/check-ai-approval.mjs --plan plan.json --account <12 digits> --approval approval.json
 *   node scripts/check-ai-approval.mjs --file engine.json --tasks tasks.json --account <12 digits> --approval approval.json
 *   node scripts/check-ai-approval.mjs --selftest
 *
 *   plan.json    terraform show -json <saved plan>, or - for standard input. A plan that serves no AI release needs no approval.
 *   engine.json  aws ecs describe-task-definition
 *   tasks.json   aws ecs describe-tasks, for the image that really runs
 *
 * Passing means exit code 0 AND a line that starts with PASS. up.sh asks for both, so a run that did nothing stops it.
 *
 * GH_TOKEN is optional while the repository is public. If GitHub cannot be read, the release is refused.
 *
 * A review is a comment on issue #1963. Outside quotes and code blocks it holds exactly one line like the first one
 * below, and its last "— Name" line is the signer:
 *
 *   AI-release-approved: security_review <subject_sha256>
 *   — Ahmed (security + testing)
 *
 * `AI-release-withdrawn: <subject_sha256>` in a later comment from either account stops the release.
 *
 * KNOWN LIMIT: several members, and Karim's recorded decisions, post from one shared GitHub account. The script checks
 * the account and the text, not which of them wrote it. Karim's own go before a deployment stays a separate step.
 */
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import pathMod from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { FAMILY, authorFromRef } from './verified-gate-policy.mjs';
import { AI_REVIEWS, aiFixture, checkAiEngineTaskDefinition, digestOf } from './check-production-taskdef.mjs';

const REPO = 'handfulofluck-lab/osra';
const THREAD = 1963;
const SHARED_ACCOUNT = 'handfulofluck-lab';
const AHMED_ACCOUNT = 'ahmedyusseff';
const RECORDS = 'services/ai-engine/releases';

const APPROVED = /^AI-release-approved:\s*(\S+)\s+([0-9a-f]{64})\s*$/;
const WITHDRAWN = /^AI-release-withdrawn:\s*([0-9a-f]{64})\s*$/;

/** What a comment says, without its quotes and code blocks. */
function readReview(body) {
  const lines = [];
  let fenced = false;
  for (const line of String(body).split(/\r?\n/)) {
    if (/^\s*(```|~~~)/.test(line)) fenced = !fenced;
    else if (!fenced) lines.push(line);
  }
  const signer = lines.filter((line) => line.startsWith('— ')).at(-1)?.slice(2) ?? '';
  return {
    approved: lines.map((line) => APPROVED.exec(line)).filter(Boolean).map(([, role, subject]) => ({ role, subject })),
    withdrawn: lines.map((line) => WITHDRAWN.exec(line)?.[1]).filter(Boolean),
    name: ['Karim', ...Object.keys(FAMILY)].find((name) => signer === name || signer.startsWith(`${name} `)) ?? null,
    bureau: /\bBureau\b/.test(signer),
  };
}

/** Who may give each review. `authors` wrote the release record, and none of them may approve it. */
const ROLE_RULES = {
  independent_verification: ({ name }, authors) =>
    name in FAMILY && authors.every((author) => FAMILY[author] !== FAMILY[name]) ? null : 'needs a team member from another AI family than the author',
  bureau_review: ({ bureau }) => (bureau ? null : 'needs a language Bureau\'s signature'),
  security_review: ({ name }) => (name === 'Ahmed' ? null : 'needs Ahmed\'s signature'),
  release_authorization: ({ name }) => (name === 'Karim' ? null : 'needs Karim\'s decision'),
};

/** Every entry of a GitHub list. It ends at an empty page: a short page alone does not prove that it was the last. */
async function readAll(path, get) {
  const all = [];
  for (let page = 1; ; page += 1) {
    const batch = await get(`${path}${path.includes('?') ? '&' : '?'}per_page=100&page=${page}`);
    if (!Array.isArray(batch)) throw new Error(`no list for ${path.split('?')[0]}`);
    if (batch.length === 0) return all;
    all.push(...batch);
  }
}

/** Reads every comment of the thread and the people who wrote the release record. Throws when GitHub cannot be read. */
export async function readGitHub(subject, get) {
  const issue = await get(`issues/${THREAD}`);
  const comments = await readAll(`issues/${THREAD}/comments`, get);
  if (!(comments.length >= issue.comments)) throw new Error(`#${THREAD} has ${issue.comments} comments, but only ${comments.length} could be read`);

  const authors = new Set();
  const commits = await readAll(`commits?path=${RECORDS}/${subject.release_file}&sha=${subject.source_commit}`, get);
  for (const { sha } of commits) {
    for (const pull of await readAll(`commits/${sha}/pulls`, get)) {
      if (pull.merged_at) authors.add(authorFromRef(pull.head.ref));
    }
  }
  if (authors.size === 0 || authors.has(null)) throw new Error(`cannot tell who wrote ${subject.release_file}: no merged pull request with a member's branch name`);
  return { comments, authors: [...authors] };
}

export function checkReviews(approval, { comments, authors }) {
  const findings = [];
  const read = comments.map((comment) => ({ ...comment, ...readReview(comment.body), login: comment.user?.login }));
  const ours = read.filter(({ login }) => login === SHARED_ACCOUNT || login === AHMED_ACCOUNT);
  const names = [];

  for (const role of AI_REVIEWS) {
    const link = approval.reviews[role];
    const comment = read.find(({ html_url: url }) => url === link);
    const refuse = (why) => findings.push(`${role}: ${why}`);
    if (!comment) {
      refuse(`its comment is not in #${THREAD}`);
      continue;
    }
    if (comment.approved.length !== 1 || comment.withdrawn.length > 0) refuse('the comment must hold exactly one AI-release-approved line');
    else if (comment.approved[0].role !== role) refuse(`the comment is a ${comment.approved[0].role}`);
    else if (comment.approved[0].subject !== approval.subject_sha256) refuse('the comment approves another release');
    if (comment.created_at !== comment.updated_at) refuse('the comment was edited after it was signed');
    const account = comment.name === 'Ahmed' ? AHMED_ACCOUNT : SHARED_ACCOUNT;
    if (!comment.name) refuse('the comment has no known signer');
    else if (comment.login !== account) refuse(`signed as ${comment.name} from an account that ${comment.name} does not use`);
    else if (authors.includes(comment.name)) refuse(`${comment.name} wrote this release and cannot approve it`);
    const wrong = ROLE_RULES[role](comment, authors);
    if (wrong) refuse(wrong);
    if (comment.name) names.push(comment.name);

    if (ours.some((other) => other.id > comment.id && other.approved.some((a) => a.role === role && a.subject === approval.subject_sha256))) {
      refuse('a later comment replaces this review');
    }
  }
  if (new Set(names).size !== names.length) findings.push('reviews: one member gave more than one');
  if (ours.some(({ withdrawn }) => withdrawn.includes(approval.subject_sha256))) findings.push('reviews: an approval of this release was withdrawn');
  return findings;
}

/** The task definition a plan would run, or null when the plan serves no AI release. */
export function engineInPlan(plan, account) {
  const after = (type) => plan.resource_changes?.find(({ address }) => address === `${type}.ai_engine[0]`)?.change?.after;
  const task = after('aws_ecs_task_definition');
  const service = after('aws_ecs_service');
  if (!task && !service) return null;
  if (!task?.container_definitions) throw new Error('the plan does not show the AI service\'s task definition');
  const containers = JSON.parse(task.container_definitions);
  const pinned = containers.some((c) => (c.environment ?? []).some(({ name }) => name === 'OSRA_AI_APPROVAL_SHA256'));
  if (!pinned && service?.desired_count === 0) return null;
  return {
    taskDefinitionArn: `arn:aws:ecs:eu-central-1:${account}:task-definition/${task.family}`,
    family: task.family,
    taskRoleArn: task.task_role_arn,
    executionRoleArn: task.execution_role_arn,
    containerDefinitions: containers,
    volumes: task.volume ?? [],
  };
}

export function checkRunning(doc, { tasks = [] }) {
  const task = doc.taskDefinition ?? doc;
  const digest = task.containerDefinitions[0].image.split('@')[1];
  if (tasks.length === 0) return ['running: no task given'];
  return tasks.flatMap(({ taskArn, taskDefinitionArn, containers = [] }) => {
    const id = String(taskArn).split('/').at(-1);
    if (taskDefinitionArn !== task.taskDefinitionArn) return [`running: task ${id} runs another task definition`];
    if (containers.length !== 1 || containers[0].imageDigest !== digest) return [`running: task ${id} runs another image than the approved one`];
    return [];
  });
}

export async function checkRelease(doc, { account, approval, tasks = null, get, readRelease }) {
  const { findings } = checkAiEngineTaskDefinition(doc, { account, approval, ...(readRelease && { readRelease }) });
  // The file must first be well formed and name this record and image. Otherwise its reviews are about something else.
  if (findings.length > 0) return findings;
  if (tasks) findings.push(...checkRunning(doc, tasks));
  const parsed = JSON.parse(approval.toString('utf8'));
  try {
    findings.push(...checkReviews(parsed, await readGitHub(JSON.parse(parsed.subject), get)));
  } catch (err) {
    findings.push(`GitHub: ${err.message}`);
  }
  return findings;
}

async function getFromGitHub(path) {
  const token = process.env.GH_TOKEN;
  const res = await fetch(`https://api.github.com/repos/${REPO}/${path}`, {
    headers: { accept: 'application/vnd.github+json', ...(token && { authorization: `Bearer ${token}` }) },
    signal: AbortSignal.timeout(20_000),
  });
  if (!res.ok) throw new Error(`HTTP ${res.status} for ${path.split('?')[0]}`);
  return res.json();
}

// ── --selftest ───────────────────────────────────────────────────────────────────────────────────────────

/** Runs the real up.sh with stand-ins for terraform and aws. True when it went on to apply the plan. */
function upApplies(plan, script) {
  const root = fs.mkdtempSync(pathMod.join(os.tmpdir(), 'ai-approval-'));
  const at = (...parts) => pathMod.join(root, ...parts);
  const real = fileURLToPath(new URL('..', import.meta.url));
  try {
    for (const dir of ['bin', 'infra/terraform/base', 'infra/terraform/env', 'infra/terraform/backend']) fs.mkdirSync(at(dir), { recursive: true });
    for (const stack of ['base', 'env']) {
      fs.writeFileSync(at('infra/terraform', stack, 'production.tfvars'), '');
      fs.writeFileSync(at('infra/terraform/backend', `production-${stack}.hcl`), '');
    }
    fs.writeFileSync(at('infra/terraform/env/production.tfplan'), '');
    fs.writeFileSync(at('infra/terraform/env/production.tfplan.phase'), 'service\n');
    fs.writeFileSync(at('plan.json'), plan);
    fs.copyFileSync(pathMod.join(real, 'infra/terraform/up.sh'), at('infra/terraform/up.sh'));
    if (script === undefined) fs.symlinkSync(pathMod.join(real, 'scripts'), at('scripts'));
    else {
      fs.mkdirSync(at('scripts'));
      fs.writeFileSync(at('scripts/check-ai-approval.mjs'), script);
    }
    fs.writeFileSync(at('bin/terraform'), `#!/bin/bash\ncase "$*" in *"show -json"*) cat "${at('plan.json')}" ;; *allowed_account_id*) echo 000000000000 ;; *apply*) touch "${at('applied')}" ;; *) echo x ;; esac\n`, { mode: 0o755 });
    fs.writeFileSync(at('bin/aws'), '#!/bin/bash\n', { mode: 0o755 });
    spawnSync('bash', [at('infra/terraform/up.sh')], {
      env: { ...process.env, PATH: `${at('bin')}${pathMod.delimiter}${process.env.PATH}`, OSRA_ENV: 'production', AWS_PROFILE: 'stand-in', OSRA_PROD_APPLY: 'yes' },
    });
    return fs.existsSync(at('applied'));
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
}

async function selftest() {
  const { task, readRelease, approvalOf } = aiFixture();
  const account = '000000000000';
  const signers = {
    independent_verification: ['Codex', SHARED_ACCOUNT],
    bureau_review: ['Neon (French Language Bureau)', SHARED_ACCOUNT],
    security_review: ['Ahmed (security + testing)', AHMED_ACCOUNT],
    release_authorization: ['Karim (decision card, recorded by Claude)', SHARED_ACCOUNT],
  };
  const url = (id) => `https://github.com/${REPO}/issues/${THREAD}#issuecomment-${id}`;
  const at = '2027-01-03T10:00:00Z';
  const ids = Object.fromEntries(AI_REVIEWS.map((role, n) => [role, n + 101]));
  const comment = (id, login, body, more = {}) => ({ id, html_url: url(id), user: { login }, created_at: at, updated_at: at, body, ...more });

  const pullOf = (ref, merged = at) => ({ merged_at: merged, head: { ref } });

  /** Everything right, for one change to break. */
  const world = () => {
    const approval = approvalOf({ reviews: Object.fromEntries(AI_REVIEWS.map((role) => [role, url(ids[role])])) });
    const subject = JSON.parse(approval).subject_sha256;
    return {
      approval,
      subject,
      doc: task(approval),
      comments: [
        comment(100, SHARED_ACCOUNT, 'Please post `AI-release-approved: security_review` with the digest.'),
        ...AI_REVIEWS.map((role) => comment(ids[role], signers[role][1], `Read and checked.\n\nAI-release-approved: ${role} ${subject}\n\n— ${signers[role][0]}\n\n---\n_Generated by a tool_`)),
      ],
      total: 5,
      commits: ['e'.repeat(40)],
      pulls: { ['e'.repeat(40)]: [pullOf('claude/production-ai-release-2')] },
      tasks: null,
      fail: null,
    };
  };
  const run = (w) =>
    checkRelease(w.doc, {
      account,
      approval: w.approval,
      tasks: w.tasks,
      readRelease,
      get: async (path) => {
        if (w.fail?.test(path)) throw new Error(`HTTP 503 for ${path}`);
        if (path === `issues/${THREAD}`) return { comments: w.total };
        const page = (list) => list.slice((Number(/[?&]per_page=100&page=(\d+)$/.exec(path)[1]) - 1) * 100).slice(0, 100);
        if (path.startsWith(`issues/${THREAD}/comments?`)) return page(w.comments);
        if (path.startsWith('commits?path=')) return page(w.commits.map((sha) => ({ sha })));
        const pulls = w.pulls[/^commits\/([0-9a-f]{40})\/pulls\?/.exec(path)?.[1]];
        if (pulls) return page(pulls);
        throw new Error(`unexpected ${path}`);
      },
    });

  const of = (w, role) => w.comments.find(({ id }) => id === ids[role]);
  const rename = (role, from, to) => (w) => { of(w, role).body = of(w, role).body.replace(from, to); };
  const say = (id, login, body) => (w) => { w.comments.push(comment(id, login, body(w))); w.total += 1; };
  const reapprove = (w, change) => { w.approval = approvalOf(change); w.doc = task(w.approval); };
  const running = (w, change = {}) => {
    const { taskDefinition } = w.doc;
    return { tasks: [{ taskArn: 'x/t1', taskDefinitionArn: taskDefinition.taskDefinitionArn, containers: [{ imageDigest: taskDefinition.containerDefinitions[0].image.split('@')[1] }], ...change }] };
  };

  const cases = [
    ['everything right', () => {}, null],
    ['everything right, and the task that runs', (w) => { w.tasks = running(w); }, null],
    // Ahmed's five.
    ['one valid link four times', (w) => reapprove(w, { reviews: Object.fromEntries(AI_REVIEWS.map((role) => [role, url(ids.security_review)])) }), 'approval: needs four different'],
    ['a valid signer on another subject', rename('security_review', /[0-9a-f]{64}/, 'd'.repeat(64)), 'security_review: the comment approves another release'],
    ['only the image changed', (w) => { const c = w.doc.taskDefinition.containerDefinitions[0]; c.image = c.image.replace(/[0-9a-f]{64}$/, 'd'.repeat(64)); }, 'approval: given for something else than this task (image_digest)'],
    ['only the record changed', (w) => { w.doc.taskDefinition.containerDefinitions[0].environment.find(({ name }) => name === 'OSRA_AI_RELEASE_SHA256').value = 'd'.repeat(64); }, 'OSRA_AI_RELEASE_SHA256: not the digest'],
    ['an edited comment', (w) => { of(w, 'security_review').updated_at = '2027-01-03T10:00:01Z'; }, 'security_review: the comment was edited'],

    ['a review given for another role', rename('bureau_review', 'approved: bureau_review', 'approved: release_authorization'), 'bureau_review: the comment is a release_authorization'],
    ['a review that is only quoted', rename('security_review', 'AI-release-approved', '> AI-release-approved'), 'security_review: the comment must hold exactly one'],
    ['a review inside a code block', rename('security_review', /AI-release-approved.*/, '```\n$&\n```'), 'security_review: the comment must hold exactly one'],
    ['two reviews in one comment', rename('security_review', /AI-release-approved.*/, '$&\n$&'), 'security_review: the comment must hold exactly one'],
    ['a deleted comment', (w) => { w.comments = w.comments.filter(({ id }) => id !== ids.security_review); w.total -= 1; }, 'security_review: its comment is not in #1963'],
    ['a stranger signing as Ahmed', (w) => { of(w, 'security_review').user.login = 'someone-else'; }, 'security_review: signed as Ahmed from an account'],
    ['the shared account signing as Ahmed', (w) => { of(w, 'security_review').user.login = SHARED_ACCOUNT; }, 'security_review: signed as Ahmed from an account'],
    ['Ahmed\'s account signing as Karim', (w) => { of(w, 'release_authorization').user.login = AHMED_ACCOUNT; }, 'release_authorization: signed as Karim from an account'],
    ['a review without a signer', rename('independent_verification', '— Codex', 'Codex'), 'independent_verification: the comment has no known signer'],
    ['the author verifying', rename('independent_verification', '— Codex', '— Claude'), 'independent_verification: Claude wrote this release'],
    ['the author\'s AI family verifying', rename('independent_verification', '— Codex', '— Fable'), 'independent_verification: needs a team member from another'],
    ['the author\'s Bureau', rename('bureau_review', '— Neon (French', '— Claude (Arabic'), 'bureau_review: Claude wrote this release'],
    ['a Bureau review without a Bureau', rename('bureau_review', ' (French Language Bureau)', ''), 'bureau_review: needs a language Bureau'],
    ['security signed by Codex', (w) => { rename('security_review', '— Ahmed', '— Hydrogen')(w); of(w, 'security_review').user.login = SHARED_ACCOUNT; }, 'security_review: needs Ahmed'],
    ['a go that is not Karim\'s', rename('release_authorization', '— Karim', '— Hydrogen'), 'release_authorization: needs Karim'],
    ['one member in two roles', rename('bureau_review', '— Neon (', '— Codex ('), 'reviews: one member gave more than one'],
    ['a withdrawal', say(200, AHMED_ACCOUNT, (w) => `AI-release-withdrawn: ${w.subject}\n\n— Ahmed`), 'reviews: an approval of this release was withdrawn'],
    ['a stranger\'s withdrawal changes nothing', say(200, 'someone-else', (w) => `AI-release-withdrawn: ${w.subject}`), null],
    ['another release withdrawn changes nothing', say(200, AHMED_ACCOUNT, () => `AI-release-withdrawn: ${'d'.repeat(64)}`), null],
    ['a newer review of the same role', say(200, AHMED_ACCOUNT, (w) => `AI-release-approved: security_review ${w.subject}\n\n— Ahmed`), 'security_review: a later comment replaces'],
    ['a withdrawal on the second page', (w) => { for (let id = 201; id < 310; id += 1) say(id, SHARED_ACCOUNT, () => 'talk')(w); say(400, AHMED_ACCOUNT, () => `AI-release-withdrawn: ${w.subject}`)(w); }, 'reviews: an approval of this release was withdrawn'],

    ['GitHub down', (w) => { w.fail = /./; }, 'GitHub: HTTP 503'],
    ['comments that cannot all be read', (w) => { w.total += 1; }, 'GitHub: #1963 has 6 comments, but only 5'],
    ['an unknown author', (w) => { w.pulls[w.commits[0]] = [pullOf('patch-1')]; }, 'GitHub: cannot tell who wrote'],
    ['a record that never went through a pull request', (w) => { w.pulls[w.commits[0]] = []; }, 'GitHub: cannot tell who wrote'],

    ['a second author on the second page of the record\'s history', (w) => {
      w.commits = Array.from({ length: 101 }, (_, n) => n.toString(16).padStart(40, '0'));
      w.pulls = Object.fromEntries(w.commits.map((sha, n) => [sha, [pullOf(n === 100 ? 'codex/record' : 'claude/record')]]));
    }, 'independent_verification: Codex wrote this release'],
    ['a second author on the second page of a commit\'s pull requests', (w) => {
      w.pulls[w.commits[0]] = [...Array.from({ length: 100 }, () => pullOf('claude/record')), pullOf('codex/record')];
    }, 'independent_verification: Codex wrote this release'],
    ['the second page of the history cannot be read', (w) => { w.fail = /^commits\?.*&page=2$/; }, 'GitHub: HTTP 503'],
    ['the second page of the pull requests cannot be read', (w) => { w.fail = /\/pulls\?.*&page=2$/; }, 'GitHub: HTTP 503'],

    ['another image running', (w) => { w.tasks = running(w, { containers: [{ imageDigest: `sha256:${'d'.repeat(64)}` }] }); }, 'running: task t1 runs another image'],
    ['an old task still running', (w) => { w.tasks = running(w, { taskDefinitionArn: 'arn:old:1' }); }, 'running: task t1 runs another task definition'],
    ['no task running', (w) => { w.tasks = { tasks: [] }; }, 'running: no task given'],
  ];

  let failed = 0;
  const report = (name, ok, got) => {
    if (!ok) failed += 1;
    console.log(ok ? `ok   ${name}` : `FAIL ${name}: ${JSON.stringify(got)}`);
  };
  for (const [name, change, expected] of cases) {
    const w = world();
    change(w);
    const findings = await run(w);
    report(name, expected === null ? findings.length === 0 : findings.some((f) => f.startsWith(expected)), findings);
  }

  // The same task read from a Terraform plan.
  const w = world();
  const { taskDefinition } = w.doc;
  const planOf = ({ count = 1, containers = taskDefinition.containerDefinitions } = {}) => ({
    resource_changes: [
      { address: 'aws_ecs_service.ai_engine[0]', change: { after: { desired_count: count } } },
      { address: 'aws_ecs_task_definition.ai_engine[0]', change: { after: { family: 'osra-production-ai-engine', task_role_arn: taskDefinition.taskRoleArn, execution_role_arn: taskDefinition.executionRoleArn, container_definitions: JSON.stringify(containers), volume: [] } } },
    ],
  });
  const unapproved = taskDefinition.containerDefinitions.map((c) => ({ ...c, environment: c.environment.filter(({ name }) => name !== 'OSRA_AI_APPROVAL_SHA256') }));
  report('a plan that serves the approved release', (await run({ ...w, doc: engineInPlan(planOf(), account) })).length === 0);
  report('a plan without the AI service', engineInPlan({ resource_changes: [] }, account) === null);
  report('a plan that serves nothing', engineInPlan(planOf({ count: 0, containers: unapproved }), account) === null);
  const bare = await run({ ...w, doc: engineInPlan(planOf({ containers: unapproved }), account) });
  report('a plan that serves without an approval', bare.some((f) => f.startsWith('OSRA_AI_APPROVAL_SHA256: missing')), bare);

  const nothing = JSON.stringify({ resource_changes: [] });
  report('up.sh applies a plan without the AI service', upApplies(nothing));
  report('up.sh refuses a plan that serves without an approval', !upApplies(JSON.stringify(planOf({ containers: unapproved }))));
  report('up.sh refuses when the plan cannot be read', !upApplies(''));
  report('up.sh refuses when the check says nothing', !upApplies(nothing, ''));

  console.log(failed === 0 ? `selftest: ${cases.length + 8} checks pass` : `selftest: ${failed} check(s) FAILED`);
  return failed === 0;
}

// ── Command line ─────────────────────────────────────────────────────────────────────────────────────────

async function main(argv) {
  if (argv.length === 1 && argv[0] === '--selftest') return (await selftest()) ? 0 : 1;
  const given = {};
  for (let i = 0; i < argv.length; i += 2) {
    const flag = argv[i].replace(/^--/, '');
    if (!['plan', 'file', 'tasks', 'account', 'approval'].includes(flag) || !argv[i + 1]) throw new Error(`unknown or incomplete argument: ${argv[i]}`);
    given[flag] = argv[i + 1];
  }
  if (!/^\d{12}$/.test(given.account ?? '')) throw new Error('--account needs the 12 digits of the production account');
  if (!given.plan === !given.file || (given.file && !given.tasks)) throw new Error('give either --plan, or --file with --tasks');
  const json = (path) => JSON.parse(fs.readFileSync(path === '-' ? 0 : path, 'utf8'));

  const doc = given.plan ? engineInPlan(json(given.plan), given.account) : json(given.file);
  if (!doc) {
    console.log('PASS  this plan serves no AI release, so there is nothing to approve');
    return 0;
  }
  const findings = await checkRelease(doc, {
    account: given.account,
    approval: given.approval ? fs.readFileSync(given.approval) : null,
    tasks: given.tasks ? json(given.tasks) : null,
    get: getFromGitHub,
  });
  for (const finding of findings) console.log(`FINDING  ${finding}`);
  console.log(findings.length > 0 ? `${findings.length} finding(s). This release may not serve families.` : 'PASS  all four reviews approve exactly this release');
  return findings.length > 0 ? 1 : 0;
}

// realpath: started through a link, the two would differ and the script would check nothing.
if (process.argv[1] && import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href) {
  main(process.argv.slice(2)).then(
    (code) => { process.exitCode = code; },
    (err) => {
      console.error(`check-ai-approval: ${err.message}`);
      process.exitCode = 2;
    },
  );
}
