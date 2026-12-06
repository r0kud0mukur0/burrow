import test from 'node:test';
import assert from 'node:assert/strict';
import { deleteProjectSummary, deleteProjectError } from '../../web/projects.js';
import { scopeSummary } from '../../web/integration-scopes.js';

const preview = { project_id: 'p', name: 'Site', archived: true, chats: 3, artifacts: 4, goals: 2, knowledge: 1, members: 2, active_runs: 0 };

test('delete summary says what is lost and what stays', () => {
  assert.deepEqual(deleteProjectSummary(preview, false), [
    'Deletes 2 goals and 1 knowledge item, along with the project’s instructions and map.',
    '3 chats will move to Chats.',
    '4 artifacts will stay in your Library.',
    '2 people will lose access.',
  ]);
  assert.equal(deleteProjectSummary(preview, true)[0], 'Deletes 3 chats, 2 goals and 1 knowledge item, along with the project’s instructions and map.');
  assert.ok(!deleteProjectSummary(preview, true).some(line => line.includes('move to Chats')));
  assert.deepEqual(deleteProjectSummary({ ...preview, chats: 0, artifacts: 0, goals: 0, knowledge: 0, members: 1 }), [
    'Deletes the project’s instructions and map.',
    '1 person will lose access.',
  ]);
});

test('delete errors are explained in plain words', () => {
  assert.match(deleteProjectError({ status: 409, message: 'A chat in this project has a reply in progress. Stop it' }), /still replying/);
  assert.match(deleteProjectError({ status: 409, message: 'Archive the project before deleting it' }), /Archive it again/);
  assert.match(deleteProjectError({ status: 404, message: 'not found' }), /only its owner/);
});

test('an empty integration scope means no projects, never all', () => {
  assert.equal(scopeSummary({ all_projects: true, project_ids: [] }), 'All projects and personal chats');
  assert.equal(scopeSummary({ all_projects: false, project_ids: [] }), 'No projects (its project was deleted)');
  assert.equal(scopeSummary({ all_projects: false }), 'No projects (its project was deleted)');
  assert.equal(scopeSummary({ all_projects: false, project_ids: ['a', 'b'] }), '2 projects');
});
