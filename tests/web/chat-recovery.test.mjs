import assert from 'node:assert/strict';
import test from 'node:test';
import { RunController } from '../../web/runs.js';

test('recovery replaces partial output while preserving completed activity', () => {
  const message = {content:'Saved progress. Incomplete answer',thinking:'partial',liveThinkingActive:true};
  const completed = [{id:'tool',name:'write_file',done:true,ok:true}];
  const chat = {currentAssistant:()=>message,assistantId:'answer',toolActivities:new Map([['answer',completed]]),
    updateStreamingNode(){},scheduleUpdate(){}};
  const controller = new RunController(chat);
  controller.apply({event:'run.preempted',data:{content:'Saved progress. ',thinking:''}});
  controller.apply({event:'run.retrying',data:{model:'api:fixture/gemini',attempt:1,delay_seconds:2}});
  assert.equal(chat.retrying,true);
  assert.equal(message.content,'Saved progress. ');
  assert.equal(message.liveThinkingActive,false);
  assert.equal(chat.toolActivities.get('answer'),completed);
  controller.apply({event:'run.retry_resumed',data:{}});
  assert.equal(chat.retrying,false);
  controller.apply({event:'message.delta',data:{text:'Finished.'}});
  assert.equal(message.content,'Saved progress. Finished.');
});


test('fallback changes the reply model without changing the selected chat model', () => {
  const message = {model:'api:fixture/gemini'};
  const chat = {model:'api:fixture/gemini',retrying:true,currentAssistant:()=>message,renderMessages(){}};
  const controller = new RunController(chat);
  controller.apply({event:'run.model_changed',data:{model:'api:fixture/backup'}});
  assert.equal(message.model,'api:fixture/backup');
  assert.equal(chat.model,'api:fixture/gemini');
  assert.equal(chat.retrying,false);
});
