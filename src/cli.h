#import <Foundation/Foundation.h>
#import <stdio.h>

typedef struct {
  const char *shortFlag;
  const char *longFlag;
  const char *description;
} OptionSpec;

typedef enum {
  ArgKindValues = 0,
  ArgKindCommands,
  ArgKindFreeform,
} ArgKind;

typedef struct {
  const char *usage;
  const char *zshLabel;
  ArgKind kind;
  const char *values;
  BOOL showInSummary;
} ArgSpec;

typedef struct {
  const char *name;
  const char *description;
  const OptionSpec *options;
  size_t optionCount;
  const ArgSpec *args;
  size_t argCount;
} CommandSpec;

BOOL UseColor(FILE *stream);
const CommandSpec *FindCommand(const char *name);
void PrintUsage(void);
void PrintCommandUsage(const CommandSpec *spec);
void PrintZshCompletion(void);
void PrintBashCompletion(void);
void PrintFishCompletion(void);
int UsageError(const char *helpCmd, const char *fmt, ...)
    __attribute__((format(printf, 2, 3)));
