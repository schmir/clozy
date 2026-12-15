//! The functions that the host does for a program: files, the environment, the
//! process. The runtime and the host agree on this list. A function has its
//! number in the list, and the name that programs use. `builtin` is the name
//! that the host looks up in `value.Builtin`.

pub const Op = struct { program: []const u8, builtin: []const u8 };

pub const list = [_]Op{
    .{ .program = "command-line-args", .builtin = "command_line_args" },
    .{ .program = "clozy-version", .builtin = "clozy_version" },
    .{ .program = "exit", .builtin = "exit" },
    .{ .program = "getenv", .builtin = "getenv" },
    .{ .program = "os/slurp", .builtin = "slurp" },
    .{ .program = "os/spit", .builtin = "spit" },
    .{ .program = "os/check-io-opts", .builtin = "os_check_io_opts" },
    .{ .program = "os/environ", .builtin = "os_environ" },
    .{ .program = "os/setenv", .builtin = "os_setenv" },
    .{ .program = "os/cwd", .builtin = "os_cwd" },
    .{ .program = "os/pid", .builtin = "os_pid" },
    .{ .program = "os/arch", .builtin = "os_arch" },
    .{ .program = "os/name", .builtin = "os_name" },
    .{ .program = "os/clock", .builtin = "os_clock" },
    .{ .program = "os/time", .builtin = "os_time" },
    .{ .program = "os/tty?", .builtin = "os_tty" },
    .{ .program = "os/exe", .builtin = "os_exe" },
    .{ .program = "os/random-hex", .builtin = "os_random_hex" },
    .{ .program = "os/stat", .builtin = "os_stat" },
    .{ .program = "os/lstat", .builtin = "os_lstat" },
    .{ .program = "os/list-dir", .builtin = "os_list_dir" },
    .{ .program = "os/realpath", .builtin = "os_realpath" },
    .{ .program = "os/mkdir", .builtin = "os_mkdir" },
    .{ .program = "os/mkdirs", .builtin = "os_mkdirs" },
    .{ .program = "os/create-file", .builtin = "os_create_file" },
    .{ .program = "os/rename", .builtin = "os_rename" },
    .{ .program = "os/remove", .builtin = "os_remove" },
    .{ .program = "os/rm-rf", .builtin = "os_rm_rf" },
    .{ .program = "os/chmod", .builtin = "os_chmod" },
    .{ .program = "os/set-times", .builtin = "os_set_times" },
    .{ .program = "os/symlink", .builtin = "os_symlink" },
    .{ .program = "os/readlink", .builtin = "os_readlink" },
    .{ .program = "os/hardlink", .builtin = "os_hardlink" },
    .{ .program = "os/copy-file", .builtin = "os_copy_file" },
    .{ .program = "os/access", .builtin = "os_access" },
    .{ .program = "os/spawn", .builtin = "os_spawn" },
    .{ .program = "os/read-fd", .builtin = "os_read_fd" },
    .{ .program = "os/close-fd", .builtin = "os_close_fd" },
    .{ .program = "os/wait-pid", .builtin = "os_wait_pid" },
    .{ .program = "os/kill", .builtin = "os_kill" },
    .{ .program = "os/signal-watch", .builtin = "os_signal_watch" },
    .{ .program = "os/signal-fd", .builtin = "os_signal_fd" },
    .{ .program = "os/signal-read", .builtin = "os_signal_read" },
    .{ .program = "os/signal-reset", .builtin = "os_signal_reset" },
    .{ .program = "os/signal-ignore", .builtin = "os_signal_ignore" },
    .{ .program = "os/write-fd", .builtin = "os_write_fd" },
    .{ .program = "os/columns", .builtin = "os_columns" },
    // Compile a file and add it to the running program. Only a host that has a
    // compiler can do it. It gives the index of the code that runs the file.
    .{ .program = "%load-module", .builtin = "load_module" },
    // A question to the compiler, while a macro runs: (%compiler query arg).
    // Only the compiler can answer, so only a macro can ask. See Expander.ask.
    .{ .program = "%compiler", .builtin = "compiler" },
};

/// The tags of the bytes that carry a value between the runtime and the host.
/// A number is 8 bytes, little endian. A length is 4 bytes.
pub const Tag = struct {
    pub const nil = 0;
    pub const false_ = 1;
    pub const true_ = 2;
    /// A number of 8 bytes.
    pub const int = 3;
    /// A length, then the bytes.
    pub const string = 4;
    pub const keyword = 5;
    /// A length, then that many values.
    pub const vector = 6;
    /// A length, then that many keys and values, one after the other.
    pub const map = 7;
    /// Like a keyword. A symbol is code, as data.
    pub const symbol = 10;
    /// A length, then that many values: a list.
    pub const list = 11;
    /// A float of 8 bytes, little endian.
    pub const float = 12;
    /// In a request only: a string that is in the memory of the runtime, as the
    /// address of its bytes and the number of them (4 bytes each). The host reads
    /// it there, so a big string is not copied into the request.
    pub const string_ref = 13;
    /// A length, then that many values: a set.
    pub const set = 14;
    /// In a reply only: the name of the error as a string, then a value (the path, or nil).
    pub const failure = 9;
};
