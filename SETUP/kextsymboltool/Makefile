export MakeInc_cmd=${SRCROOT}/makedefs/MakeInc.cmd
export MakeInc_def=${SRCROOT}/makedefs/MakeInc.def
export MakeInc_rule=${SRCROOT}/makedefs/MakeInc.rule
export MakeInc_dir=${SRCROOT}/makedefs/MakeInc.dir

include $(MakeInc_cmd)
include $(MakeInc_def)

OBJS = kextsymboltool.o

# Host program: it reads and writes Mach-O but runs where the build runs.
# HOST_TOOL_* (makedefs/MakeInc.cmd) keep the Darwin SDK flags on Darwin and
# add SETUP/portable, which supplies the Mach-O declarations, elsewhere.
CFLAGS = $(HOST_TOOL_CFLAGS) -g -O0 -I$(SOURCE) -I. $(HOST_TOOL_INCLUDES)

WARNFLAGS = -Wall

LDFLAGS = $(HOST_TOOL_LDFLAGS)

# libstdc++ provides __cxa_demangle; GNU ld needs it after the objects.
LIBS = -lstdc++

kextsymboltool: $(OBJS)
	@$(LOG_HOST_LD) "$@"
	$(_v)$(HOST_CC) $(LDFLAGS) -o $@ $^ $(LIBS)
	@$(LOG_HOST_CODESIGN) "$@"
	$(_v)env CODESIGN_ALLOCATE=$(HOST_CODESIGN_ALLOCATE) $(HOST_CODESIGN) -s - $@

%.o: %.c
	@$(LOG_HOST_CC) "$@"
	$(_v)$(HOST_CC) $(WARNFLAGS) $(CFLAGS) -c -o $@ $<

do_build_setup:: kextsymboltool

include $(MakeInc_rule)
include $(MakeInc_dir)
