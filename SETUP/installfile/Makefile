export MakeInc_cmd=${SRCROOT}/makedefs/MakeInc.cmd
export MakeInc_def=${SRCROOT}/makedefs/MakeInc.def
export MakeInc_rule=${SRCROOT}/makedefs/MakeInc.rule
export MakeInc_dir=${SRCROOT}/makedefs/MakeInc.dir

include $(MakeInc_cmd)
include $(MakeInc_def)

# setmode()/getmode() live in Darwin's libc; elsewhere they come from
# SETUP/portable/portable_mode.c (see the portability note in that file).
ifeq ($(shell uname -s),Darwin)
OBJS = installfile.o
else
OBJS = installfile.o portable_mode.o
endif

CFLAGS = $(HOST_TOOL_CFLAGS) -g -O0 -I$(SOURCE) -I. $(HOST_TOOL_INCLUDES)

WARNFLAGS = -Wall

LDFLAGS = $(HOST_TOOL_LDFLAGS)

installfile: $(OBJS)
	@$(LOG_HOST_LD) "$@"
	$(_v)$(HOST_CC) $(LDFLAGS) -o $@ $^
	@$(LOG_HOST_CODESIGN) "$@"
	$(_v)env CODESIGN_ALLOCATE=$(HOST_CODESIGN_ALLOCATE) $(HOST_CODESIGN) -s - $@

%.o: %.c
	@$(LOG_HOST_CC) "$@"
	$(_v)$(HOST_CC) $(WARNFLAGS) $(CFLAGS) -c -o $@ $<

portable_mode.o: $(SRCROOT)/SETUP/portable/portable_mode.c
	@$(LOG_HOST_CC) "$@"
	$(_v)$(HOST_CC) $(WARNFLAGS) $(CFLAGS) -c -o $@ $<

do_build_setup:: installfile

include $(MakeInc_rule)
include $(MakeInc_dir)
