#!/bin/bash
# Dotfiles installation script
# Links static dotfiles and copies AI client configuration into the home directory.

set -e

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AI_DIR="$DOTFILES_DIR/ai"
BACKUP_DIR="$HOME/.dotfiles_backup/$(date +%Y%m%d_%H%M%S)"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

backup_and_link() {
	local src="$1"
	local dest="$2"

	if [ -L "$dest" ]; then
		# Already a symlink (from previous install), just remove it
		rm "$dest"
	elif [ -e "$dest" ]; then
		# Real file, back it up
		mkdir -p "$BACKUP_DIR"
		log_warn "Backing up existing $dest to $BACKUP_DIR/"
		mv "$dest" "$BACKUP_DIR/"
	fi

	mkdir -p "$(dirname "$dest")"
	ln -sf "$src" "$dest"
	log_info "Linked $dest -> $src"
}

backup_and_copy() {
	local src="$1"
	local dest="$2"
	local relative_dest
	local backup_dest

	if [ -e "$dest" ] || [ -L "$dest" ]; then
		relative_dest="${dest#"$HOME"/}"
		backup_dest="$BACKUP_DIR/$relative_dest"
		mkdir -p "$(dirname "$backup_dest")"
		log_warn "Backing up existing $dest to $backup_dest"
		mv "$dest" "$backup_dest"
	fi

	mkdir -p "$(dirname "$dest")"
	if [ -d "$src" ]; then
		cp -R "$src" "$dest"
	else
		cp "$src" "$dest"
	fi
	log_info "Copied $src -> $dest"
}

# Warn for unresolved MCP env placeholders like ${VAR} or $VAR.
warn_missing_mcp_env_vars() {
	local source="$1"
	local missing_vars
	missing_vars=$(
		jq -r '
			(.mcpServers // . // {})
			| to_entries[]
			| (.value.env // {})
			| to_entries[]
			| select(.value | type == "string" and test("^\\$\\{?[A-Za-z_][A-Za-z0-9_]*\\}?$"))
			| (.value | capture("^\\$\\{?(?<name>[A-Za-z_][A-Za-z0-9_]*)\\}?$").name) as $name
			| select((env[$name] // "") == "")
			| $name
		' "$source" | sort -u
	)

	if [ -n "$missing_vars" ]; then
		while IFS= read -r var_name; do
			[ -n "$var_name" ] || continue
			log_warn "MCP env var $var_name is not set; omitting it during sync"
		done <<<"$missing_vars"
	fi
}

# Resolve MCP source JSON into concrete values by replacing ${VAR}/$VAR from shell env.
# Supports target-specific overrides via <target>Args (e.g. codexArgs, geminiArgs),
# which fully replace the base args when syncing for that target.
resolve_mcp_source() {
	local source="$1"
	local resolved="$2"
	local target="${3:-claude}"

	jq --arg target "$target" '
		def resolve_value:
			if type == "string" and test("^\\$\\{?[A-Za-z_][A-Za-z0-9_]*\\}?$") then
				capture("^\\$\\{?(?<name>[A-Za-z_][A-Za-z0-9_]*)\\}?$").name as $name
				| (env[$name] // null)
			else
				.
			end;

		def resolve_env:
			((. // {})
				| to_entries
				| map(
					(.value | resolve_value) as $resolved
					| select($resolved != null)
					| { key: .key, value: $resolved }
				)
				| from_entries);

		($target + "Args") as $override_key |

		{
			mcpServers: (
				(.mcpServers // . // {})
				| with_entries(
					.value = (
						if (.value.url // null) != null then
							{
								type: (.value.type // "http"),
								url: .value.url
							}
						else
							{
								command: .value.command,
								args: (
									if (.value[$override_key] // null) != null
									then .value[$override_key]
									else (.value.args // [])
									end
								),
								env: (.value.env | resolve_env)
							}
						end
					)
				)
			)
		}
	' "$source" >"$resolved"
}

# Sync MCP servers into ~/.claude.json.
sync_claude_mcp() {
	local source="$1"
	local dest="$2"

	if ! command -v jq >/dev/null 2>&1; then
		log_warn "jq not found; skipping Claude MCP sync"
		return
	fi
	if [ ! -f "$source" ]; then
		log_warn "MCP source not found at $source; skipping Claude MCP sync"
		return
	fi

	local resolved
	local tmp
	resolved=$(mktemp)
	tmp=$(mktemp)

	resolve_mcp_source "$source" "$resolved" claude

	if [ -f "$dest" ]; then
		jq --slurpfile mcp "$resolved" '.mcpServers = ($mcp[0].mcpServers // {})' "$dest" >"$tmp"
	else
		jq -n --slurpfile mcp "$resolved" '{ mcpServers: ($mcp[0].mcpServers // {}) }' >"$tmp"
	fi

	mv "$tmp" "$dest"
	rm -f "$resolved"
	log_info "Synced Claude MCP servers to $dest"
}

# Sync MCP servers into a managed block inside ~/.codex/config.toml.
sync_codex_mcp() {
	local source="$1"
	local dest="$2"
	local begin_marker="# BEGIN MCP SERVERS (managed by dotfiles)"
	local end_marker="# END MCP SERVERS (managed by dotfiles)"

	if ! command -v jq >/dev/null 2>&1; then
		log_warn "jq not found; skipping Codex MCP sync"
		return
	fi
	if [ ! -f "$source" ]; then
		log_warn "MCP source not found at $source; skipping Codex MCP sync"
		return
	fi

	local resolved
	local base_tmp
	local block_tmp
	local output_tmp
	resolved=$(mktemp)
	base_tmp=$(mktemp)
	block_tmp=$(mktemp)
	output_tmp=$(mktemp)

	resolve_mcp_source "$source" "$resolved" codex

	if [ -f "$dest" ]; then
		# Self-healing: strip the managed marker lines wherever they are (Codex
		# rewrites config.toml at runtime and may drop one of them), and strip
		# every [mcp_servers.*] table since all MCP servers are managed by
		# mcp-servers.json. This is a no-op on a freshly copied base config.
		awk -v begin="$begin_marker" -v end="$end_marker" '
			$0 == begin { next }
			$0 == end { next }
			/^\[mcp_servers/ { inmcp=1; next }
			/^\[/ { inmcp=0 }
			inmcp { next }
			{ print }
		' "$dest" >"$base_tmp"
	else
		: >"$base_tmp"
	fi

	jq -r '
		(.mcpServers // {})
		| to_entries[]
		| select((.value.command // "") != "" or (.value.url // "") != "")
		| "[mcp_servers.\(.key | @json)]",
			(if (.value.url // "") != "" then
				"url = \(.value.url | @json)"
			else
				"command = \(.value.command | @json)",
				(if ((.value.args // []) | length) > 0 then "args = \((.value.args // []) | @json)" else empty end),
				(if ((.value.env // {}) | length) > 0 then
					"env = { " + ((.value.env // {}) | to_entries | map((.key | @json) + " = " + (.value | @json)) | join(", ")) + " }"
				else empty end)
			end),
			""
	' "$resolved" >"$block_tmp"

	cat "$base_tmp" >"$output_tmp"
	if [ -s "$block_tmp" ]; then
		if [ -s "$output_tmp" ]; then
			echo "" >>"$output_tmp"
		fi
		echo "$begin_marker" >>"$output_tmp"
		cat "$block_tmp" >>"$output_tmp"
		echo "$end_marker" >>"$output_tmp"
	fi

	mkdir -p "$(dirname "$dest")"
	mv "$output_tmp" "$dest"
	rm -f "$resolved" "$base_tmp" "$block_tmp"
	log_info "Synced Codex MCP servers to $dest"
}

echo "=========================================="
echo "        Dotfiles Installation Script"
echo "=========================================="
echo ""

# Zsh
if [ -f "$DOTFILES_DIR/zsh/.zshrc" ]; then
	backup_and_link "$DOTFILES_DIR/zsh/.zshrc" "$HOME/.zshrc"
fi
if [ -f "$DOTFILES_DIR/zsh/.zimrc" ]; then
	backup_and_link "$DOTFILES_DIR/zsh/.zimrc" "$HOME/.zimrc"
fi
if [ -f "$DOTFILES_DIR/zsh/.p10k.zsh" ]; then
	backup_and_link "$DOTFILES_DIR/zsh/.p10k.zsh" "$HOME/.p10k.zsh"
fi

# Vim
if [ -f "$DOTFILES_DIR/vim/.vimrc" ]; then
	backup_and_link "$DOTFILES_DIR/vim/.vimrc" "$HOME/.vimrc"
fi
if [ -f "$DOTFILES_DIR/vim/coc-settings.json" ]; then
	backup_and_link "$DOTFILES_DIR/vim/coc-settings.json" "$HOME/.vim/coc-settings.json"
fi

# Tmux
if [ -f "$DOTFILES_DIR/tmux/.tmux.conf" ]; then
	backup_and_link "$DOTFILES_DIR/tmux/.tmux.conf" "$HOME/.tmux.conf"
fi

# Git
if [ -f "$DOTFILES_DIR/git/.gitconfig" ]; then
	backup_and_copy "$DOTFILES_DIR/git/.gitconfig" "$HOME/.gitconfig"
fi

# Ghostty
if [ -f "$DOTFILES_DIR/ghostty/config.ghostty" ]; then
	GHOSTTY_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/ghostty"
	# Ghostty loads both `config` and `config.ghostty`, and on macOS it loads
	# Application Support after the XDG directory, so leftovers there would
	# override or duplicate this config. Remove old links; warn about files.
	for stale_dir in "$GHOSTTY_DIR" "$HOME/Library/Application Support/com.mitchellh.ghostty"; do
		for stale in "$stale_dir/config" "$stale_dir/config.ghostty"; do
			[ "$stale" = "$GHOSTTY_DIR/config.ghostty" ] && continue
			if [ -L "$stale" ]; then
				rm "$stale"
				log_info "Removed stale Ghostty config link $stale"
			elif [ -e "$stale" ]; then
				log_warn "Ghostty also loads $stale; move it away so it does not override the dotfiles config"
			fi
		done
	done
	backup_and_link "$DOTFILES_DIR/ghostty/config.ghostty" "$GHOSTTY_DIR/config.ghostty"
fi

# Herdr app: link only personal files; shipped layouts, mods and app state stay
# under Herdr's control.
if [ -d "$DOTFILES_DIR/herdr" ]; then
	HERDR_DIR="${HERDR_APP_HOME:-$HOME/.config/herdr-app}"
	for herdr_file in keys.json settings.json themes/vesper.json layouts/my-main.json; do
		backup_and_link "$DOTFILES_DIR/herdr/$herdr_file" "$HERDR_DIR/$herdr_file"
	done
fi

# Neovim
if [ -d "$DOTFILES_DIR/nvim" ]; then
	backup_and_link "$DOTFILES_DIR/nvim" "$HOME/.config/nvim"
fi

# AI clients
if [ -d "$AI_DIR" ]; then
	ANTIGRAVITY_DIR="$HOME/.gemini/antigravity-cli"
	CLAUDE_DIR="$HOME/.claude"
	CODEX_DIR="$HOME/.codex"
	COPILOT_DIR="$HOME/.copilot"
	INSTRUCTIONS_SOURCE="$AI_DIR/instructions.md"
	MCP_SOURCE="$AI_DIR/mcp-servers.json"

	# Shared global instructions
	if [ -f "$INSTRUCTIONS_SOURCE" ]; then
		backup_and_copy "$INSTRUCTIONS_SOURCE" "$CLAUDE_DIR/CLAUDE.md"
		backup_and_copy "$INSTRUCTIONS_SOURCE" "$CODEX_DIR/AGENTS.md"
		backup_and_copy "$INSTRUCTIONS_SOURCE" "$COPILOT_DIR/copilot-instructions.md"
	fi

	# Antigravity CLI
	if [ -f "$AI_DIR/antigravity/settings.json" ]; then
		backup_and_copy "$AI_DIR/antigravity/settings.json" "$ANTIGRAVITY_DIR/settings.json"
	fi
	if [ -f "$AI_DIR/antigravity/statusline.sh" ]; then
		backup_and_copy "$AI_DIR/antigravity/statusline.sh" "$ANTIGRAVITY_DIR/statusline.sh"
	fi

	# Claude Code
	if [ -f "$AI_DIR/claude/settings.json" ]; then
		backup_and_copy "$AI_DIR/claude/settings.json" "$CLAUDE_DIR/settings.json"
	fi
	if [ -f "$AI_DIR/claude/statusline.sh" ]; then
		backup_and_copy "$AI_DIR/claude/statusline.sh" "$CLAUDE_DIR/statusline.sh"
	fi

	# Codex CLI
	if [ -f "$AI_DIR/codex/config.toml" ]; then
		backup_and_copy "$AI_DIR/codex/config.toml" "$CODEX_DIR/config.toml"
	fi

	# MCP servers are synced to Claude and Codex from one source of truth.
	if [ -f "$MCP_SOURCE" ]; then
		if command -v jq >/dev/null 2>&1; then
			warn_missing_mcp_env_vars "$MCP_SOURCE"
		fi
		sync_claude_mcp "$MCP_SOURCE" "$HOME/.claude.json"
		sync_codex_mcp "$MCP_SOURCE" "$CODEX_DIR/config.toml"
	fi
fi

echo ""
echo "=========================================="
log_info "Installation complete!"
if [ -d "$BACKUP_DIR" ]; then
	log_warn "Backups saved to: $BACKUP_DIR"
fi
echo "=========================================="
