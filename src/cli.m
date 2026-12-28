#import "cli.h"

#import <stdarg.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

#define ARRAY_COUNT(a) (sizeof(a) / sizeof((a)[0]))

static const OptionSpec kGlobalOptions[] = {
    {"-h", "--help", "Print this help and exit"},
    {"-V", "--version", "Print version and exit"},
};

static const OptionSpec kRunOptions[] = {
    {NULL, "--silent", "Disable sound effects"},
    {NULL, "--webauthn", "Detect browser WebAuthn FIDO2 prompts"},
};

static const OptionSpec kPreviewOptions[] = {
    {NULL, "--silent", "Disable sound effects"},
};

static const ArgSpec kPreviewArgs[] = {
    {"[confirm|timeout]", "outcome", ArgKindValues, "confirm timeout", YES},
    {"[seconds]", "seconds", ArgKindFreeform, NULL, NO},
};

static const ArgSpec kCompletionArgs[] = {
    {"<bash|zsh|fish>", "shell", ArgKindValues, "bash zsh fish", YES},
};

static const ArgSpec kHelpArgs[] = {
    {"[command]", "command", ArgKindCommands, NULL, YES},
};

static const CommandSpec kCommands[] = {
    {"run", "Listen for YubiKey touch prompts", kRunOptions,
     ARRAY_COUNT(kRunOptions), NULL, 0},
    {"preview", "Preview the notch HUD animation (default confirm, 3s)",
     kPreviewOptions, ARRAY_COUNT(kPreviewOptions), kPreviewArgs,
     ARRAY_COUNT(kPreviewArgs)},
    {"status", "Check if yknotch is running", NULL, 0, NULL, 0},
    {"doctor", "Check daemon, smartcard, FIDO2, and log stream health", NULL, 0,
     NULL, 0},
    {"completion", "Generate shell completion script", NULL, 0, kCompletionArgs,
     ARRAY_COUNT(kCompletionArgs)},
    {"version", "Print version and exit", NULL, 0, NULL, 0},
    {"help", "Print help and exit", NULL, 0, kHelpArgs, ARRAY_COUNT(kHelpArgs)},
};

static const size_t kCommandCount = ARRAY_COUNT(kCommands);
static const size_t kGlobalOptionCount = ARRAY_COUNT(kGlobalOptions);

BOOL UseColor(FILE *stream) {
  if (!isatty(fileno(stream))) {
    return NO;
  }
  const char *noColor = getenv("NO_COLOR");
  if (noColor && noColor[0] != '\0') {
    return NO;
  }
  const char *term = getenv("TERM");
  if (term && strcmp(term, "dumb") == 0) {
    return NO;
  }
  return YES;
}

const CommandSpec *FindCommand(const char *name) {
  for (size_t i = 0; i < kCommandCount; i++) {
    if (strcmp(kCommands[i].name, name) == 0) {
      return &kCommands[i];
    }
  }
  return NULL;
}

static void PrintCommandNames(BOOL leadingSpace) {
  for (size_t i = 0; i < kCommandCount; i++) {
    printf("%s%s", (i == 0 && !leadingSpace) ? "" : " ", kCommands[i].name);
  }
}

static void PrintOptionLine(const OptionSpec *opt, BOOL color) {
  const char *c = color ? "\033[36m" : "";
  const char *r = color ? "\033[0m" : "";
  char label[48];
  if (opt->shortFlag) {
    snprintf(label, sizeof(label), "%s, %s", opt->shortFlag, opt->longFlag);
  } else {
    snprintf(label, sizeof(label), "%s", opt->longFlag);
  }
  printf("  %s%-28s%s %s\n", c, label, r, opt->description);
}

void PrintUsage(void) {
  BOOL color = UseColor(stdout);
  const char *b = color ? "\033[1m" : "";
  const char *d = color ? "\033[2m" : "";
  const char *c = color ? "\033[36m" : "";
  const char *r = color ? "\033[0m" : "";

  printf("%sUsage:%s %syknotch%s %s<command> [options]%s\n\n%sCommands:%s\n", b,
         r, c, r, d, r, b, r);
  for (size_t i = 0; i < kCommandCount; i++) {
    const char *summaryArg = "";
    if (kCommands[i].argCount > 0 && kCommands[i].args[0].showInSummary) {
      summaryArg = kCommands[i].args[0].usage;
    }
    printf("  %s%-10s%s %s%-17s%s %s\n", c, kCommands[i].name, r, d, summaryArg,
           r, kCommands[i].description);
  }
  printf("\n%sOptions:%s\n", b, r);
  for (size_t i = 0; i < kGlobalOptionCount; i++) {
    PrintOptionLine(&kGlobalOptions[i], color);
  }
  printf("\n%sRun 'yknotch <command> --help' for command options.%s\n", d, r);
}

void PrintCommandUsage(const CommandSpec *spec) {
  BOOL color = UseColor(stdout);
  const char *b = color ? "\033[1m" : "";
  const char *d = color ? "\033[2m" : "";
  const char *c = color ? "\033[36m" : "";
  const char *r = color ? "\033[0m" : "";

  printf("%sUsage:%s %syknotch %s%s", b, r, c, spec->name, r);
  if (spec->optionCount > 0) {
    printf(" %s[options]%s", d, r);
  }
  for (size_t i = 0; i < spec->argCount; i++) {
    printf(" %s%s%s", d, spec->args[i].usage, r);
  }
  printf("\n\n%s.\n", spec->description);

  printf("\n%sOptions:%s\n", b, r);
  for (size_t i = 0; i < spec->optionCount; i++) {
    PrintOptionLine(&spec->options[i], color);
  }
  PrintOptionLine(&kGlobalOptions[0], color);
}

static void PrintZshOptionSpec(const OptionSpec *opt, BOOL trailingBackslash) {
  const char *cont = trailingBackslash ? " \\" : "";
  if (opt->shortFlag) {
    printf("            '(%s %s)'{%s,%s}'[%s]'%s\n", opt->shortFlag, opt->longFlag,
           opt->shortFlag, opt->longFlag, opt->description, cont);
  } else {
    printf("            '%s[%s]'%s\n", opt->longFlag, opt->description, cont);
  }
}

void PrintZshCompletion(void) {
  const OptionSpec *helpOpt = &kGlobalOptions[0];

  printf("#compdef yknotch\n\n"
         "_yknotch() {\n"
         "  local context state state_descr line\n"
         "  typeset -A opt_args\n"
         "  local -a commands\n"
         "  commands=(\n");
  for (size_t i = 0; i < kCommandCount; i++) {
    printf("    '%s:%s'\n", kCommands[i].name, kCommands[i].description);
  }
  printf("  )\n\n"
         "  _arguments -C \\\n");
  for (size_t i = 0; i < kGlobalOptionCount; i++) {
    const OptionSpec *opt = &kGlobalOptions[i];
    printf("    '(%s %s)'{%s,%s}'[%s]' \\\n", opt->shortFlag, opt->longFlag,
           opt->shortFlag, opt->longFlag, opt->description);
  }
  printf("    '1:command:->command' \\\n"
         "    '*::arg:->args'\n\n"
         "  case \"$state\" in\n"
         "    command)\n"
         "      _describe -t commands 'yknotch command' commands\n"
         "      ;;\n"
         "    args)\n"
         "      case \"$words[1]\" in\n");

  for (size_t i = 0; i < kCommandCount; i++) {
    const CommandSpec *cmd = &kCommands[i];
    if (cmd->optionCount == 0 && cmd->argCount == 0) {
      continue;
    }

    BOOL usesSubcommandState = NO;
    for (size_t j = 0; j < cmd->argCount; j++) {
      if (cmd->args[j].kind == ArgKindCommands) {
        usesSubcommandState = YES;
      }
    }

    printf("        %s)\n"
           "          _arguments%s \\\n",
           cmd->name, usesSubcommandState ? " -C" : "");
    for (size_t j = 0; j < cmd->optionCount; j++) {
      PrintZshOptionSpec(&cmd->options[j], YES);
    }
    PrintZshOptionSpec(helpOpt, cmd->argCount > 0);
    for (size_t j = 0; j < cmd->argCount; j++) {
      const ArgSpec *arg = &cmd->args[j];
      const char *cont = (j + 1 < cmd->argCount) ? " \\" : "";
      if (arg->kind == ArgKindValues) {
        printf("            '%zu:%s:(%s)'%s\n", j + 1, arg->zshLabel,
               arg->values, cont);
      } else if (arg->kind == ArgKindCommands) {
        printf("            '%zu:%s:->subcommand'%s\n", j + 1, arg->zshLabel,
               cont);
      } else {
        printf("            '%zu:%s:'%s\n", j + 1, arg->zshLabel, cont);
      }
    }
    if (usesSubcommandState) {
      printf("          if [[ \"$state\" == subcommand ]]; then\n"
             "            _describe -t commands 'yknotch command' commands\n"
             "          fi\n");
    }
    printf("          ;;\n");
  }

  printf("        *)\n"
         "          _arguments \\\n");
  PrintZshOptionSpec(helpOpt, NO);
  printf("          ;;\n"
         "      esac\n"
         "      ;;\n"
         "  esac\n"
         "}\n\n"
         "if [[ \"$funcstack[1]\" == \"_yknotch\" ]]; then\n"
         "  _yknotch \"$@\"\n"
         "else\n"
         "  compdef _yknotch yknotch\n"
         "fi\n");
}

void PrintBashCompletion(void) {
  printf("_yknotch() {\n"
         "  local cur cmd\n"
         "  COMPREPLY=()\n"
         "  cur=\"${COMP_WORDS[COMP_CWORD]}\"\n\n"
         "  if [[ $COMP_CWORD -eq 1 ]]; then\n"
         "    COMPREPLY=( $(compgen -W \"");
  PrintCommandNames(NO);
  for (size_t i = 0; i < kGlobalOptionCount; i++) {
    printf(" %s %s", kGlobalOptions[i].shortFlag, kGlobalOptions[i].longFlag);
  }
  printf("\" -- \"$cur\") )\n"
         "    return 0\n"
         "  fi\n\n"
         "  cmd=\"${COMP_WORDS[1]}\"\n"
         "  case \"$cmd\" in\n");

  for (size_t i = 0; i < kCommandCount; i++) {
    const CommandSpec *cmd = &kCommands[i];
    if (cmd->optionCount == 0 && cmd->argCount == 0) {
      continue;
    }

    printf("    %s)\n"
           "      COMPREPLY=( $(compgen -W \"",
           cmd->name);
    BOOL needSpace = NO;
    for (size_t j = 0; j < cmd->argCount; j++) {
      const ArgSpec *arg = &cmd->args[j];
      if (arg->kind == ArgKindValues && arg->values) {
        printf("%s%s", needSpace ? " " : "", arg->values);
        needSpace = YES;
      } else if (arg->kind == ArgKindCommands) {
        PrintCommandNames(needSpace);
        needSpace = YES;
      }
    }
    for (size_t j = 0; j < cmd->optionCount; j++) {
      const OptionSpec *opt = &cmd->options[j];
      if (opt->shortFlag) {
        printf("%s%s", needSpace ? " " : "", opt->shortFlag);
        needSpace = YES;
      }
      printf("%s%s", needSpace ? " " : "", opt->longFlag);
      needSpace = YES;
    }
    printf("%s-h --help\" -- \"$cur\") )\n"
           "      ;;\n",
           needSpace ? " " : "");
  }

  printf("    *)\n"
         "      COMPREPLY=( $(compgen -W \"-h --help\" -- \"$cur\") )\n"
         "      ;;\n"
         "  esac\n"
         "}\n\n"
         "complete -F _yknotch yknotch\n");
}

void PrintFishCompletion(void) {
  const OptionSpec *helpOpt = &kGlobalOptions[0];

  printf("function __yknotch_cmd\n"
         "  set -l cmd (commandline -opc)\n"
         "  set -e cmd[1]\n"
         "  set -l pos\n"
         "  for arg in $cmd\n"
         "    string match -q -- '-*' $arg; or set -a pos $arg\n"
         "  end\n"
         "  test (count $pos) -ge 1; and test \"$pos[1]\" = \"$argv[1]\"\n"
         "  and begin; test (count $argv) -lt 2; or test (count $pos) -eq "
         "$argv[2]; end\n"
         "end\n\n"
         "complete -c yknotch -f\n");
  for (size_t i = 0; i < kGlobalOptionCount; i++) {
    const OptionSpec *opt = &kGlobalOptions[i];
    printf(
        "complete -c yknotch -n \"__fish_use_subcommand\" -s %c -l %s -d "
        "\"%s\"\n",
        opt->shortFlag[1], opt->longFlag + 2, opt->description);
  }
  for (size_t i = 0; i < kCommandCount; i++) {
    printf(
        "complete -c yknotch -n \"__fish_use_subcommand\" -a \"%s\" -d "
        "\"%s\"\n",
        kCommands[i].name, kCommands[i].description);
  }
  printf(
      "complete -c yknotch -n \"not __fish_use_subcommand\" -s %c -l %s -d "
      "\"%s\"\n",
      helpOpt->shortFlag[1], helpOpt->longFlag + 2, helpOpt->description);

  for (size_t i = 0; i < kCommandCount; i++) {
    const CommandSpec *cmd = &kCommands[i];
    for (size_t j = 0; j < cmd->optionCount; j++) {
      const OptionSpec *opt = &cmd->options[j];
      printf("complete -c yknotch -n \"__yknotch_cmd %s\" ", cmd->name);
      if (opt->shortFlag) {
        printf("-s %c ", opt->shortFlag[1]);
      }
      printf("-l %s -d \"%s\"\n", opt->longFlag + 2, opt->description);
    }
    for (size_t j = 0; j < cmd->argCount; j++) {
      const ArgSpec *arg = &cmd->args[j];
      if (arg->kind == ArgKindValues && arg->values) {
        printf("complete -c yknotch -n \"__yknotch_cmd %s; and not "
               "__fish_seen_subcommand_from %s\" -a \"%s\"\n",
               cmd->name, arg->values, arg->values);
      } else if (arg->kind == ArgKindCommands) {
        printf("complete -c yknotch -n \"__yknotch_cmd %s %zu\" -a \"",
               cmd->name, j + 1);
        PrintCommandNames(NO);
        printf("\"\n");
      }
    }
  }
}

int UsageError(const char *helpCmd, const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  vfprintf(stderr, fmt, ap);
  va_end(ap);
  fprintf(stderr, "\nTry '%s --help' for more information.\n", helpCmd);
  return 2;
}
