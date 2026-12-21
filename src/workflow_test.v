module main

import gsadv { AgentIsolation, AgentRun, EditSession, Repository }
import os
import json2

fn test_review_diff_choices() ! {
	orig := 'summary: Old\nseverity: high\n---\nBefore\n'
	proposed := 'summary: New\nseverity: high\n---\nAfter\n'
	diff := gsadv.review_diff('Review notes', orig, proposed)!
	assert gsadv.apply_review_diff(orig, diff)! == proposed
	assert gsadv.apply_review_diff(orig, diff.replace('+summary: New\n', ''))!.starts_with('severity: high\n')
	assert gsadv.apply_review_diff(orig, diff.replace('-summary: Old\n', ''))!.starts_with('summary: Old\nsummary: New\n')
	assert gsadv.apply_review_diff(orig, diff.replace(' severity: high', ' severity: low'))!.contains('severity: low\n')
	assert gsadv.apply_review_diff(orig, diff.replace('+After', '+Reworded'))!.ends_with('Reworded\n')
	// Removing both sides rejects the replacement without consuming the next line.
	assert gsadv.apply_review_diff(orig, diff.replace('-summary: Old\n+summary: New\n', ''))!.starts_with('summary: Old\nseverity: high\n')
}

fn test_review_diff_rejects_damage() ! {
	orig := 'summary: Old\n---\nBefore\n'
	diff := gsadv.review_diff('', orig, 'summary: New\n---\nAfter\n')!
	for damaged in [diff.all_before('@@'), diff + 'broken\n',
		diff.replace('-Before', '-not in original'), diff.replace('@@ -1,3', '@@ -2,3'),
		diff + ' extra context\n', diff + '@@ -1,3 +1,3 @@\n'] {
		if result := gsadv.apply_review_diff(orig, damaged) {
			assert false, 'accepted damaged diff: ${result}'
		}
	}
}

fn test_review_diff_empty_and_single_line() ! {
	assert gsadv.review_diff('No changes', 'same\n', 'same\n')! == ''
	assert gsadv.apply_review_diff('old\n', gsadv.review_diff('', 'old\n', 'new\n')!)! == 'new\n'
	assert gsadv.apply_review_diff('', gsadv.review_diff('', '', 'new\n')!)! == 'new\n'
	assert gsadv.apply_review_diff('old', gsadv.review_diff('', 'old', 'new')!)! == 'new\n'
}

fn test_saved_ai_reply() ! {
	notes, text := ai_reply('Review notes\n\nsummary: Revised\n---\nDetails\n')!
	assert notes == 'Review notes'
	assert gsadv.parse_advisory(text)!.summary == 'Revised'
	bare_notes, bare_text := ai_reply('summary: Revised\n---\nDetails\n')!
	assert bare_notes == ''
	assert bare_text == text
	if _, _ := ai_reply('unfinished analysis') {
		assert false, 'accepted a reply without an advisory'
	}
}

fn test_recovery_sessions_do_not_overwrite_previous_work() ! {
	api := Repository{ repo: 'owner/repo' }
	a := gsadv.start_edit(api, 'GHSA-test', 'review', 'original', 'prompt')!
	b := gsadv.start_edit(api, 'GHSA-test', 'review', 'other original', 'other prompt')!
	defer {
		os.rmdir_all(a) or {}
		os.rmdir_all(b) or {}
	}
	assert a != b
	assert os.read_file(os.join_path(a, 'original.md'))! == 'original'
	assert os.read_file(os.join_path(a, 'prompt.txt'))! == 'prompt'
	assert os.read_file(os.join_path(b, 'original.md'))! == 'other original'
}

fn test_claude_progress_keeps_text_separate_from_events() ! {
	dir := gsadv.start_edit(Repository{repo: 'owner/repo'}, 'GHSA-test', 'review', '', '')!
	defer { os.rmdir_all(dir) or {} }
	path := os.join_path(dir, 'reply.txt')
	os.write_file(path, '')!
	mut stream := ClaudeStream{}
	partial := '{"type":"assistant","parent_tool_use_id":null,"message":{"content":[{"type":"thinking","thinking":"private"},{"type":"text","text":"Checking café"},{"type":"tool_use","name":"Read","input":{"file_path":"parser.c"}}]}}\n'
	for byte in partial.bytes() {
		stream.feed([byte].bytestr(), path, false)
	}
	assert stream.failure == ''
	assert os.read_file(path)! == 'Checking café\n'
	stream.feed('{"type":"assistant","parent_tool_use_id":"child","message":{"content":[{"type":"text","text":"child notes"}]}}\n', path, false)
	assert os.read_file(path)! == 'Checking café\n'
	final := 'summary: Final\n---\nVerified café\n'
	// A short-lived child may leave its last event without a trailing newline.
	stream.feed('{"type":"result","is_error":false,"result":${json2.encode(final)}}', path, true)
	assert stream.failure == ''
	assert stream.finished
	assert os.read_file(path)! == final
}

fn test_claude_completed_reply_survives_background_results() ! {
	dir := gsadv.start_edit(Repository{repo: 'owner/repo'}, 'GHSA-test', 'review', '', '')!
	defer { os.rmdir_all(dir) or {} }
	path := os.join_path(dir, 'reply.txt')
	os.write_file(path, 'Checking the fix\n')!
	mut stream := ClaudeStream{advisory: true}
	stream.feed('{"type":"result","parent_tool_use_id":"child","is_error":false,"result":"child notes"}\n', path, false)
	assert !stream.finished
	assert os.read_file(path)! == 'Checking the fix\n'
	final := 'Review notes\nsummary: Final\nseverity: low\n---\nVerified details\n'
	stream.feed('{"type":"result","is_error":false,"result":${json2.encode(final)}}\n', path, false)
	assert stream.finished
	assert os.read_file(path)! == final
	notice := 'A background lookup hit its time limit. The advisory above stands as written.'
	stream.feed('{"type":"system","subtype":"task_notification","status":"stopped"}\n', path, false)
	stream.feed('{"type":"assistant","parent_tool_use_id":null,"message":{"content":[{"type":"text","text":${json2.encode(notice)}}]}}\n', path, false)
	assert os.read_file(path)! == final
	for result in [notice, '', 'summary: Later\n---\nA later turn\n'] {
		stream.feed('{"type":"result","is_error":false,"result":${json2.encode(result)}}\n', path, false)
		assert os.read_file(path)! == final
	}
	stream.feed('{"type":"result","is_error":true,"errors":["background failure"]}', path, true)
	assert stream.failure == ''
	assert os.read_file(path)! == final
	notes, text := ai_reply(os.read_file(path)!)!
	assert notes == 'Review notes'
	assert gsadv.parse_advisory(text)!.summary == 'Final'
}

fn test_claude_permission_denials_belong_to_the_completed_turn() ! {
	dir := gsadv.start_edit(Repository{repo: 'owner/repo'}, 'report', 'fix', '', '')!
	defer { os.rmdir_all(dir) or {} }
	path := os.join_path(dir, 'reply.txt')
	mut stream := ClaudeStream{}
	denied := '{"type":"system","subtype":"permission_denied","message":"Requires approval"}'
	stream.event(denied, path)!
	assert stream.permission_denials == 1
	stream.event('{"type":"result","result":"Done","permission_denials":[{"tool_name":"Bash"},{"tool_name":"Edit"}]}', path)!
	stream.event(denied, path)!
	assert stream.permission_denials == 2
	assert os.read_file(path)! == 'Done'
}

fn test_fix_message_fallback_preserves_complete_message_and_omits_private_details() {
	id := 'ANT-2026-TEST'
	ack := '* OSS-SCAN - ${id}'
	subject := 'Fix the fixture ##crash'
	assert fix_message_fallback('Suggested commit message\n```\n${subject}\n\n${ack}\n* Tested\n```', id) == ''
	draft := fix_message_fallback('Reason: private information\nCommit as `${subject}` after testing.', id)
	assert draft.contains('${subject}\n\n${ack}') && !draft.contains('private information')
	assert fix_message_fallback('No message provided.', id).contains('##vuln\n\n${ack}')
}

fn test_claude_waiting_result_does_not_hide_completed_advisory() ! {
	dir := gsadv.start_edit(Repository{repo: 'owner/repo'}, '', 'new', '', '')!
	defer { os.rmdir_all(dir) or {} }
	path := os.join_path(dir, 'reply.txt')
	mut stream := ClaudeStream{advisory: true}
	waiting := "I'll continue once the build notification arrives."
	stream.feed('{"type":"result","is_error":false,"result":${json2.encode(waiting)}}\n', path, false)
	assert !stream.finished
	assert os.read_file(path)! == waiting
	final := 'Verified with ASAN\nsummary: Final\nseverity: low\n---\nReproduced and fixed\n'
	stream.feed('{"type":"assistant","message":{"content":[{"type":"text","text":${json2.encode(final)}}]}}\n', path, false)
	stream.feed('{"type":"result","is_error":false,"result":${json2.encode(final)}}\n', path, false)
	assert stream.finished
	assert stream.failure == ''
	assert os.read_file(path)! == final
	stream.feed('{"type":"result","is_error":false,"result":"background notice"}\n', path, true)
	assert os.read_file(path)! == final
}

fn test_saved_reply_automatically_recovers_completed_advisory() ! {
	dir := gsadv.start_edit(Repository{repo: 'owner/repo'}, '', 'new', '', '')!
	defer { os.rmdir_all(dir) or {} }
	path := os.join_path(dir, 'reply.txt')
	final := 'Verified with ASAN\nsummary: Final\nseverity: low\n---\nReproduced and fixed\n'
	log := os.join_path(dir, 'claude.jsonl')
	os.write_file(log, [
		'{"type":"result","is_error":false,"result":"Waiting for build"}',
		'{"type":"result","parent_tool_use_id":"child","result":${json2.encode('summary: Child\n---\nChild notes\n')}}',
		'{"type":"result","is_error":true,"result":${json2.encode('summary: Failed\n---\nFailed reply\n')}}',
		'{"type":"result","result":${json2.encode('summary: Incomplete')}}',
		'{"type":"result","is_error":false,"result":${json2.encode(final)}}',
		'{"type":"result","result":${json2.encode('summary: Later\n---\nLater reply\n')}}',
		'{"type":',
	].join('\n'))!
	// A missing reply, an empty reply and an old waiting message all recover.
	for i in 0 .. 3 {
		if i > 0 { os.write_file(path, if i == 1 { '' } else { 'Waiting for build' })! }
		notes, text := saved_ai_reply(dir)!
		assert notes == 'Verified with ASAN'
		assert gsadv.parse_advisory(text)!.summary == 'Final'
		assert os.read_file(path)! == final
	}
	// Keep an existing user-repaired reply instead of replacing it from the log.
	manual := 'summary: Manual\n---\nReviewed by hand\n'
	os.write_file(path, manual)!
	_, text := saved_ai_reply(dir)!
	assert text == manual
	assert os.read_file(path)! == manual
}

fn test_resume_error_includes_command_and_preserves_partial_evidence() ! {
	dir := gsadv.start_edit(Repository{repo: 'owner/repo'}, '', 'new', '', '')!
	defer { os.rmdir_all(dir) or {} }
	path := os.join_path(dir, 'reply.txt')
	os.write_file(path, 'Waiting for build')!
	partial := 'summary: Partial\n---\nNo successful result\n'
	os.write_file(os.join_path(dir, 'claude.jsonl'), [
		'{"type":"assistant","message":{"content":[{"type":"text","text":${json2.encode(partial)}}]}}',
		'{"type":"result","is_error":true,"result":${json2.encode(partial)}}',
	].join('\n'))!
	if _ := resume_edit(dir, false) {
		assert false, 'accepted a partial or failed advisory'
	} else {
		assert err.msg().contains('no advisory in saved reply.txt')
		assert err.msg().ends_with('Resume without AI: gsadv resume ${os.quoted_path(dir)}')
	}
	assert os.read_file(path)! == 'Waiting for build'
	assert !os.exists(os.join_path(dir, 'proposed.md'))
}

fn test_claude_errors_retain_partial_reply() ! {
	dir := gsadv.start_edit(Repository{repo: 'owner/repo'}, 'GHSA-test', 'review', '', '')!
	defer { os.rmdir_all(dir) or {} }
	path := os.join_path(dir, 'reply.txt')
	os.write_file(path, 'partial review')!
	mut stream := ClaudeStream{}
	stream.feed('{"type":"result","is_error":true,"errors":["request failed"]}\n', path, true)
	assert stream.failure.contains('request failed')
	assert !stream.finished
	assert os.read_file(path)! == 'partial review'
	// System notices may carry `message` as a string.
	stream.feed('{"type":"system","subtype":"permission_denied","tool_name":"Bash","message":"ls was blocked"}\n', path, true)
	assert stream.failure.contains('request failed')
	stream.feed('not JSON\n', path, true)
	assert stream.failure.contains('invalid Claude event')
	assert os.read_file(path)! == 'partial review'
}

fn test_claude_session_takes_the_newest_run() ! {
	dir := gsadv.start_edit(Repository{repo: 'owner/repo'}, 'GHSA-test', 'review', '', '')!
	defer { os.rmdir_all(dir) or {} }
	log := os.join_path(dir, 'claude.jsonl')
	assert claude_session(log) == ''
	os.write_file(log, [
		'{"type":"system","subtype":"init","session_id":"first"}',
		'{"type":"result","is_error":true,"result":"boom"}',
		'{"type":"system","subtype":"init","session_id":"second"}',
		'{"type":"system","subtype":"permission_denied","message":"blocked"}',
	].join('\n'))!
	assert claude_session(log) == 'second'
}

fn test_follow_up_author_requires_one_git_identity() ! {
	assert follow_up_identity('  Alex Pérez <alex+test@example.com>  ')! == 'Alex Pérez <alex+test@example.com>'
	for bad in ['', 'Alex', '<a@b>', 'Alex <>', 'Alex <a@>', 'Alex <a b@c>', 'Alex <a@b> other',
		'Alex <a@b>\nOther <b@c>', 'Alex\r <a@b>', 'Alex <a@b><b@c>'] {
		if _ := follow_up_identity(bad) { assert false, 'accepted invalid author: ${bad}' }
	}
}

fn test_only_user_requests_select_a_separate_merge_commit() ! {
	author := "Alex O'Neil <alex+test@example.com>"
	for ctx in ['Make a second commit as ${author}.', 'Put the test in a separate commit by ${author}',
		'Use two commits. The second commit as ${author} should fix the tests.',
		'Do not touch docs. Make a separate commit with author ${author}.',
		'Please create a 2nd commit as "${author}" to add tests.',
		'Add the fixture in a follow-up commit authored by ${author}'] {
		assert requested_follow_up(ctx)? == author
	}
	for ctx in ['Make a second commit as me.', 'Create another commit for the test',
		'Add the tests in their own commit.', 'Use two commits', 'Do a followup commit'] {
		assert requested_follow_up(ctx)? == ''
	}
	for ctx in ['', 'Add tests', 'Do not make a second commit', "Don't use two commits",
		'Review the second commit as ${author}', 'Squash the two commits', 'See another commit',
		'Check the fixes in the second commit',
		'Mention ${author} in the squash message'] {
		assert requested_follow_up(ctx) == none, ctx
	}
	assert requested_follow_up('Make a second commit as @alex')? == '@alex'
}

fn test_merge_context_updates_author_and_respects_panel_edits() {
	mut launch := LaunchSettings{}
	request := 'Add tests in a second commit as Alex <a@example.com>'
	launch.merge_context('', request)
	assert launch.follow_up_commit && launch.follow_up_author == 'Alex <a@example.com>'
	launch.merge_context(request, 'Add tests')
	assert !launch.follow_up_commit && launch.follow_up_author == ''
	launch.merge_context('', request)
	launch.follow_up_author = 'Another <b@example.com>'
	launch.merge_context(request, request + '. Run the tests.')
	assert launch.options() == ['--follow-up-author', 'Another <b@example.com>']
	launch.merge_context('Add tests', 'Add tests in a second commit')
	assert launch.follow_up_author == 'Another <b@example.com>'
	launch.merge_context('Make a second commit as @alex', 'Make a second commit as @alex and test')
	assert launch.follow_up_author == 'Another <b@example.com>'
	launch.follow_up_commit = false
	assert launch.options().len == 0
}

fn test_pr_merge_requires_one_message_per_commit() ! {
	assert !prompt_pr_single.contains('Blocked: Select the follow-up')
	assert pr_merge_blocked('Blocked: Select the follow-up commit option (o or --follow-up-commit).', false) == merge_mode_conflict
	assert pr_merge_blocked('Blocked: Branch changed', false) == 'Blocked: Branch changed'
	first := 'Commit message:\nApply the parser change'
	second := '\n\nFollow-up message:\nHandle old syntax'
	message, follow_up := pr_merge_messages(first + second, true)!
	assert message == 'Apply the parser change'
	assert follow_up == 'Handle old syntax'
	for bad in [first, 'Commit message:' + second, first + second + second, first + '\nFollow-up message:\n```'] {
		if _, _ := pr_merge_messages(bad, true) {
			assert false, 'accepted incomplete or ambiguous messages: ${bad}'
		}
	}
	if _, _ := pr_merge_messages(first + second, false) {
		assert false, 'accepted an unsolicited second commit'
	} else {
		assert err.msg() == merge_mode_conflict
	}
}

fn test_agent_command_resumes_a_saved_conversation() {
	invocation := AgentInvocation{edits: true, add_dir: '/tmp/report', resume: 'abc123'}
	resumed := invocation.agent_command(AgentRun{agent: gsadv.agents[0], kind: 'fix'})
	assert resumed.contains('--resume "\$4"')
	assert resumed.contains('--permission-mode auto')
	sandbox := AgentRun{agent: gsadv.agents[0], kind: 'fix', isolation: AgentIsolation{kind: 'claude-bash'}}
	assert invocation.agent_command(sandbox).contains('--permission-mode acceptEdits')
	assert !invocation.agent_command(sandbox).contains('--add-dir')
	quick := AgentRun{agent: gsadv.agents[0], kind: 'quickfix'}
	assert invocation.agent_command(quick).contains('--permission-mode auto')
	assert AgentInvocation{...invocation, no_commit: true}.agent_command(quick).contains('--permission-mode acceptEdits')
	assert invocation.agent_command(AgentRun{...quick, isolation: sandbox.isolation}).contains('--permission-mode acceptEdits')
	merge := AgentRun{agent: gsadv.agents[0], kind: 'pr-merge'}
	assert invocation.agent_command(merge).contains('--permission-mode acceptEdits')
	resolver := AgentInvocation{edits: true, resolving: true}
	assert resolver.agent_command(merge).contains('--permission-mode auto')
	assert resolver.agent_command(AgentRun{...merge, isolation: sandbox.isolation}).contains('--permission-mode acceptEdits')
	separate := AgentRun{...merge, follow_up_commit: true}
	assert invocation.agent_command(separate).contains('--permission-mode auto')
	assert invocation.agent_command(AgentRun{...separate, isolation: sandbox.isolation}).contains('--permission-mode acceptEdits')
	assert !invocation.agent_command(AgentRun{agent: gsadv.agents[1]}).contains('--resume')
	assert invocation.agent_command(AgentRun{agent: 'claude -p --model custom', kind: 'fix'}) == 'claude -p --model custom'
}

fn test_continue_needs_a_saved_conversation() ! {
	dir := gsadv.start_edit(Repository{repo: 'owner/repo'}, 'GHSA-test', 'review', '', '')!
	defer { os.rmdir_all(dir) or {} }
	if _ := cmd_continue(dir) {
		assert false, 'continued without a saved conversation'
	} else {
		assert err.msg().contains('no saved Claude conversation')
	}
}

fn test_claude_tool_progress_quotes_controls_and_bounds_unicode() ! {
	command := 'printf "café"\n\tprintf "\\n"\r\x1b[2J'
	block := json2.decode[ClaudeContent]('{"type":"tool_use","name":"Bash","input":{"command":${json2.encode(command)}}}')!
	progress := claude_tool_progress(block)
	assert progress.split_into_lines().len == 2
	assert !progress.contains('\x1b') && !progress.contains('\r') && !progress.contains('\t')
	assert progress.contains(json2.encode(command))
	long := json2.decode[ClaudeContent]('{"type":"tool_use","name":"Bash","input":{"command":${json2.encode('界'.repeat(1100))}}}')!
	preview := claude_tool_progress(long).all_after('  command: ')
	assert preview == '"' + '界'.repeat(996) + '...'
	// Input-less and unfamiliar tools must not break stream decoding.
	unknown := json2.decode[ClaudeContent]('{"type":"tool_use","name":"Custom"}')!
	assert claude_tool_progress(unknown) == '[claude] tool: Custom'
}

fn test_recovered_transcript_keeps_partial_text() ! {
	dir := gsadv.start_edit(Repository{repo: 'owner/repo'}, 'GHSA-test', 'review', '', '')!
	defer { os.rmdir_all(dir) or {} }
	log := os.join_path(dir, 'claude.jsonl')
	quota := "You've hit your individual spend limit"
	lines := [
		// A previous, completed run must not leak into --last output.
		'{"type":"assistant","message":{"content":[{"type":"text","text":"old answer"}]}}',
		'{"type":"system","subtype":"task_progress","summary":"ignored"}',
		// A finished run closes with an empty result, after its reply.
		'{"type":"result","is_error":false,"result":"old answer"}',
		'{"type":"result","is_error":false,"result":""}',
		// The interrupted run: findings text, a tool call, then the quota failure.
		'{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"hidden"},{"type":"text","text":"First finding: heap overflow"},{"type":"tool_use","name":"Bash","input":{"command":"make test"}}]}}',
		'{"type":"assistant","message":{"content":[{"type":"text","text":"${quota}"}]}}',
		'{"type":"result","is_error":true,"result":"${quota}"}',
		'{"type":"result","is_error":false,"result":""}',
	]
	os.write_file(log, lines.join('\n') + '\n')!
	text := recover_chat(log, RecoverOptions{ last: true })!
	assert text.contains('First finding: heap overflow')
	assert !text.contains('old answer')
	assert !text.contains('hidden')
	assert !text.contains('make test')
	// The quota text only appears as the stop reason, never as assistant text.
	assert text.contains('Stopped:** ${quota}')
	assert text.split_into_lines().filter(it.starts_with('### ')).len == 1
	with_tools := recover_chat(log, RecoverOptions{ last: true, no_tools: false })!
	assert with_tools.contains('Bash') && with_tools.contains('make test')
	everything := recover_chat(log, RecoverOptions{})!
	assert everything.contains('old answer')
}

fn test_recovered_last_run_without_failure_is_not_a_stop() ! {
	dir := gsadv.start_edit(Repository{repo: 'owner/repo'}, 'GHSA-test', 'review', '', '')!
	defer { os.rmdir_all(dir) or {} }
	log := os.join_path(dir, 'claude.jsonl')
	lines := [
		'{"type":"assistant","message":{"content":[{"type":"text","text":"old answer"}]}}',
		'{"type":"result","is_error":false,"result":"old answer"}',
		'{"type":"result","is_error":false,"result":""}',
		'{"type":"assistant","message":{"content":[{"type":"text","text":"final answer"}]}}',
		'{"type":"result","is_error":false,"result":"final answer"}',
		'{"type":"result","is_error":false,"result":""}',
	]
	os.write_file(log, lines.join('\n') + '\n')!
	text := recover_chat(log, RecoverOptions{ last: true })!
	assert text.contains('final answer')
	assert !text.contains('old answer')
	assert !text.contains('Stopped:')
}

fn test_recovered_transcript_survives_damaged_log() ! {
	dir := gsadv.start_edit(Repository{repo: 'owner/repo'}, 'GHSA-test', 'review', '', '')!
	defer { os.rmdir_all(dir) or {} }
	log := os.join_path(dir, 'claude.jsonl')
	os.write_file(log, '{"type":"assistant","message":{"content":[{"type":"text","text":"kept"}]}}\n{"type":\n')!
	text := recover_chat(log, RecoverOptions{})!
	assert text.contains('kept')
	assert text.contains('Invalid log line')
	if _ := recover_chat(os.join_path(dir, 'missing.jsonl'), RecoverOptions{}) {
		assert false, 'accepted a missing transcript'
	}
}

fn test_cli_accepts_recovery_directory() ! {
	dir := gsadv.start_edit(Repository{repo: 'owner/repo'}, 'GHSA-test', 'review', '', '')!
	defer { os.rmdir_all(dir) or {} }
	os.write_file(os.join_path(dir, 'claude.jsonl'), '{"type":"assistant","message":{"content":[{"type":"text","text":"partial"}]}}\n')!
	out := os.join_path(dir, 'out.md')
	cmd_recover([dir, '-o', out, '--raw'])!
	assert os.read_file(out)!.contains('partial')
	if _ := cmd_recover([]string{}) {
		assert false, 'accepted a missing log'
	}
	if _ := cmd_recover([dir, '--nope']) {
		assert false, 'accepted an unknown option'
	}
}

fn test_render_prompts() {
	assert render('a {{x}} {{y}} {{', {
		'x': '{{y}}'
	}) == 'a {{y}} {{y}} {{'
	for template in [prompt_new, prompt_review, prompt_source_review, prompt_similar, prompt_pr_review] {
		assert template.contains('{{repo}}') && template.contains('{{ctx}}')
	}
	api := Repository{host: 'gitlab.com', provider: 'gitlab'}
	reply := reply_instructions(api)
	assert reply.contains('summary: <one line title') && !reply.contains('{{') && reply.ends_with(prompt_gitlab)
}

fn test_pr_review_commands() {
	gh := Repository{repo: 'o/r'}
	assert gh.pr_commands('12') == 'gh pr view 12 -R o/r --comments\ngh pr diff 12 -R o/r'
	ghe := Repository{repo: 'o/r', host: 'git.example.com'}
	assert ghe.pr_commands('12').starts_with('gh pr view 12 -R git.example.com/o/r ')
	gl := Repository{host: 'gitlab.com', repo: 'g/sub/p', provider: 'gitlab'}
	assert gl.pr_commands('3') == 'glab mr view 3 -R g/sub/p --comments\nglab mr diff 3 -R g/sub/p'
}

fn verdict_of(reply string) []string {
	verdict, reason := gsadv.fix_verdict(reply)
	return [verdict, reason]
}

fn test_fix_verdict() {
	assert verdict_of('Verdict: false positive\nReason: len is checked in the caller\n\n## Summary') == ['false positive', 'len is checked in the caller']
	assert verdict_of('**Verdict:** False-positive\n**Reason:** `guarded`') == ['false positive', 'guarded']
	assert verdict_of('Notes first\nVerdict: confirmed (ASan heap-buffer-overflow)\nReason: crashes') == ['confirmed', 'crashes']
	assert verdict_of('Verdict: Already fixed by abc123') == ['already fixed', '']
	assert verdict_of('## Summary\nno verdict here') == ['', '']
}

fn test_fix_outcome_marks_false_positives_invalid() ! {
	dir := os.join_path(os.temp_dir(), 'gsadv-fix-test-${os.getpid()}')
	os.setenv('XDG_STATE_HOME', os.join_path(dir, 'state'), true)
	defer {
		os.unsetenv('XDG_STATE_HOME')
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'wave1', 'ANT-2026-TEST', 'REPORT.md')
	os.mkdir_all(os.dir(path))!
	os.write_file(path, '```\nANT-2026-TEST  [high]  CWE-416  memory-safety\nUse after free\n```\n')!
	session := EditSession{repo: 'owner/repo', id: path, kind: 'fix', provider: 'github', host: 'github.com'}
	api := Repository{repo: 'owner/repo', host: 'github.com'}
	assert fix_outcome(session, 'Verdict: confirmed\nReason: ASan reports a use after free') == 'Verdict for ANT-2026-TEST: confirmed: ASan reports a use after free'
	assert api.marks()!.len == 0
	assert fix_outcome(session, 'no verdict').contains('no Verdict line')
	out := fix_outcome(session, 'Verdict: false positive\nReason: the pointer is reset before reuse')
	assert out.contains('Marked ANT-2026-TEST invalid')
	assert api.invalid_marks()! == {'report:ant-2026-test': 'false positive: the pointer is reset before reuse'}
}
