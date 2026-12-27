#include <setjmp.h>

// setjmp of macOS saves the signal mask with a system call, which took more
// than half the time of a program that calls the native runtime often.
// _setjmp does not save the mask, and nothing here changes it.

typedef void (*NativeCall)(void*);

// All green threads run on one OS thread, so plain statics avoid TLS setup
// (__tlv_bootstrap / __thread_vars) at startup.
static jmp_buf* active_jump;
static const void** active_result;

int clozy_native_call(NativeCall call, void* context, const void** result)
{
    jmp_buf jump;
    jmp_buf* previous_jump = active_jump;
    const void** previous_result = active_result;
    active_jump = &jump;
    active_result = result;
    *result = 0;
    int aborted = _setjmp(jump);
    if (aborted == 0) call(context);
    active_jump = previous_jump;
    active_result = previous_result;
    return aborted;
}

_Noreturn void clozy_native_abort(const void* result)
{
    *active_result = result;
    _longjmp(*active_jump, 1);
}

// Call f with the registers of the caller saved on the stack. The collector
// uses this to read the values that native code keeps in registers. _setjmp
// stores the callee-saved registers in the buffer, and the buffer is in the
// frame of this function, above the frame of f.
void clozy_spill_and_call(void (*f)(void*), void* context)
{
    jmp_buf buffer;
    _setjmp(buffer);
    f(context);
    __asm__ volatile("" : : "r"(&buffer) : "memory");
}
