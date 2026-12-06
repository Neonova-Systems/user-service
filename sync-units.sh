#!/usr/bin/env bash
set -euo pipefail

# Sync the repo's tracked systemd user units into
# ${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user as symlinks.
# Read-only unless a mode other than `status` is given.

repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
target_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"

usage() {
	cat <<'EOF'
usage: sync-units.sh [status | link [--dry-run] [--force]]

  status                 (default) report each tracked unit; never writes
  link                   point each target at the repo copy via symlink
  link --dry-run         print what link would do; writes nothing
  link --force           replace a copy whose bytes differ (backs it up)

Tracked units only: *.service and *.timer from git ls-files.
EOF
}

load_units() {
	if git -C "$repo" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
		mapfile -t units < <(git -C "$repo" ls-files -- '*.service' '*.timer')
	else
		# Not a repo: fall back to the files present in the script directory.
		units=()
		local f
		shopt -s nullglob
		for f in "$repo"/*.service "$repo"/*.timer; do
			units+=("$(basename -- "$f")")
		done
		shopt -u nullglob
	fi
}

classify() {
	local t="$1" src="$2"
	if [[ -L "$t" ]]; then
		if [[ "$(readlink -f -- "$t" 2>/dev/null)" == "$(readlink -f -- "$src" 2>/dev/null)" ]]; then
			echo linked
		else
			echo foreign-link
		fi
	elif [[ -e "$t" ]]; then
		if cmp -s -- "$t" "$src"; then
			echo copy-same
		else
			echo copy-differs
		fi
	else
		echo missing
	fi
}

do_status() {
	local unit t state bad=0
	for unit in "${units[@]}"; do
		t="$target_dir/$unit"
		state="$(classify "$t" "$repo/$unit")"
		printf '%-12s %s\n' "$state" "$unit"
		case "$state" in
			linked|copy-same) ;;
			*) bad=1 ;;
		esac
	done
	return "$bad"
}

do_link() {
	local dry_run="$1" force="$2"
	local changed=0 same=0 refused=0 unit src t state epoch bak

	for unit in "${units[@]}"; do
		src="$repo/$unit"
		t="$target_dir/$unit"
		if [[ ! -e "$src" ]]; then
			printf 'skip         %s (tracked file missing on disk)\n' "$unit"
			continue
		fi
		state="$(classify "$t" "$src")"

		case "$state" in
			linked)
				same=$((same + 1))
				continue
				;;
			copy-differs)
				if [[ "$force" -ne 1 ]]; then
					printf 'refused      %s (copy differs from repo; use --force)\n' "$unit"
					refused=$((refused + 1))
					continue
				fi
				;;
		esac

		if [[ "$dry_run" -eq 1 ]]; then
			printf 'would link   %s (was %s)\n' "$unit" "$state"
			changed=$((changed + 1))
			continue
		fi

		if [[ "$state" == copy-differs ]]; then
			epoch="$(date +%s)"
			bak="$t.bak-$epoch"
			mv -- "$t" "$bak"
			printf 'backed up    %s -> %s\n' "$unit" "$(basename -- "$bak")"
		fi
		ln -sfn -- "$src" "$t"
		printf 'linked       %s (was %s)\n' "$unit" "$state"
		changed=$((changed + 1))
	done

	if [[ "$dry_run" -eq 1 ]]; then
		printf 'summary: %d would change, %d already in sync, %d refused\n' \
			"$changed" "$same" "$refused"
	else
		printf 'summary: %d changed, %d already in sync, %d refused\n' \
			"$changed" "$same" "$refused"
		if [[ "$changed" -gt 0 ]] && command -v systemctl >/dev/null 2>&1; then
			if ! systemctl --user daemon-reload; then
				printf 'warning: systemctl --user daemon-reload failed\n' >&2
			fi
		fi
	fi

	[[ "$refused" -eq 0 ]]
}

mode=status
dry_run=0
force=0
for arg in "$@"; do
	case "$arg" in
		status|link) mode="$arg" ;;
		--dry-run) dry_run=1 ;;
		--force) force=1 ;;
		-h|--help) usage; exit 0 ;;
		*) printf 'error: unknown argument: %s\n' "$arg" >&2; usage >&2; exit 2 ;;
	esac
done

load_units

case "$mode" in
	status) do_status ;;
	link)
		if [[ "$dry_run" -eq 0 ]]; then
			mkdir -p -- "$target_dir"
		fi
		do_link "$dry_run" "$force"
		;;
esac
