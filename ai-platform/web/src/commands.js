// Pure helpers for the slash-command menu; the command list comes from GET /api/commands.

const fold = (s) => s.normalize("NFD").replace(/\p{M}/gu, "").replace(/đ/gi, "d").toLowerCase();

/** Commands matching what is typed, best first. Empty unless the input is "/" plus a partial name. */
export function matchCommands(commands, input) {
  if (!/^\/\S*$/.test(input)) return [];
  const query = fold(input.slice(1));
  const rank = (c) => {
    if (c.name === query) return 0;
    if (c.name.startsWith(query)) return 1;
    if (c.name.includes(query)) return 2;
    return fold(c.description).includes(query) ? 3 : -1;
  };
  return commands
    .map((command) => ({ command, rank: rank(command) }))
    .filter((m) => m.rank >= 0)
    .sort((a, b) => a.rank - b.rank)
    .map((m) => m.command);
}

/** Input text after picking a command; a trailing space invites the argument. */
export function completeCommand(command) {
  return `/${command.name}${command.args_hint ? " " : ""}`;
}

export function isComplete(command, input) {
  return input.toLowerCase() === `/${command.name}`;
}
