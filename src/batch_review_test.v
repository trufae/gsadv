module main

import gsadv
import os

fn test_resume_issue_review_preserves_unstaged_edits() ! {
	dir := gsadv.create_temp_dir('gsadv-issue-review-')!
	old := os.getenv('XDG_CACHE_HOME')
	os.setenv('XDG_CACHE_HOME', dir, true)
	defer {
		if old == '' { os.unsetenv('XDG_CACHE_HOME') } else { os.setenv('XDG_CACHE_HOME', old, true) }
		os.rmdir_all(dir) or {}
	}
	api := gsadv.repository_location('owner/repo', 'github', '')!
	session := gsadv.EditSession{kind: 'issue-review', repo: api.repo, id: 'https://github.com/owner/repo/issues/7'}
	os.write_file(os.join_path(dir, 'reply.txt'), 'Initial review')!
	review := finish_batch_review(dir, session, false)!
	first := api.review_drafts()![0]
	api.edit_draft(first.id, first.updated, 'Revised reply\n')!
	edited := api.review_drafts()![0]
	assert finish_batch_review(dir, session, false)! == review
	assert os.read_file(review.file)! == edited.body
	assert api.review_drafts()! == [edited]

	// A second edit in Unstaged wins over an older open editor, even on cancellation.
	path := gsadv.review_draft_path(dir, session)!
	api.edit_draft(edited.id, edited.updated, 'Newer revision')!
	for body in ['Older revision', ''] {
		if _ := gsadv.save_comment_draft(path, session.id, body, edited) {
			assert false, 'overwrote a newer draft'
		} else {
			assert err.msg().contains('Draft changed.')
		}
	}
	assert finish_batch_review(dir, session, false)! == review
	assert os.read_file(review.file)! == 'Newer revision'

	// Once the file has caught up, it can be used to continue editing.
	os.write_file(review.file, 'File revision')!
	assert finish_batch_review(dir, session, false)! == review
	assert os.read_file(review.file)! == 'File revision'
	revised := api.review_drafts()![0]
	assert revised.body == 'File revision'
	os.rm(review.file)!
	assert finish_batch_review(dir, session, false)! == review
	assert os.read_file(review.file)! == 'File revision'
	assert api.review_drafts()! == [revised]

	api.edit_draft(revised.id, revised.updated, 'Independent edit')!
	os.write_file(review.file, 'Conflicting file edit')!
	if _ := finish_batch_review(dir, session, false) {
		assert false, 'overwrote a conflicting edit'
	} else {
		assert err.msg().contains('and Unstaged changed')
	}
	assert os.read_file(review.file)! == 'Conflicting file edit'
	assert api.review_drafts()![0].body == 'Independent edit'
	os.rm(review.file)!
	os.rm(os.join_path(dir, 'reply.txt'))!
	assert finish_batch_review(dir, session, false)! == review
	assert os.read_file(review.file)! == 'Independent edit'

	// Restoring a legacy session keeps its previous file for comparison.
	os.rm(review.file + '.sync')!
	os.write_file(review.file, 'Older file')!
	assert finish_batch_review(dir, session, false)! == review
	assert os.read_file(review.file)! == 'Independent edit'
	assert os.read_file(review.file + '.previous')! == 'Older file'
	latest := api.review_drafts()![0]
	api.discard_draft(latest.id, latest.updated)!
	if _ := finish_batch_review(dir, session, false) {
		assert false, 'requeued a discarded draft'
	} else {
		assert err.msg().contains('discarded')
	}
	assert api.review_drafts()!.len == 0
}
