module main

fn fixed_in(a []string) string {
	return if a.len > 8 && a[8] != '' { a[8] } else { 'unknown' }
}

fn release_state(a []string) string {
	return if a.len > 10 { a[10] } else { 'unknown' }
}

fn release_hint(a []string) string {
	detail := if a.len > 11 { a[11] } else { fixed_in(a) }
	affected := if a.len > 9 && a[9] != '' { a[9] } else { 'unknown' }
	return 'Fixed in: ${detail} | Affected: ${affected}'
}
