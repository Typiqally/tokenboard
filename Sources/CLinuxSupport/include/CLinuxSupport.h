#ifndef TOKENBOARD_CLINUXSUPPORT_H
#define TOKENBOARD_CLINUXSUPPORT_H

/// glibc declares these only for `_GNU_SOURCE`, which Swift's Glibc module does not set.

/// `renameat2` with `RENAME_NOREPLACE`: atomically renames within `directory` and fails with `EEXIST` rather than
/// replacing `new_name`. Fails with `EINVAL` on a filesystem that cannot promise that.
int tokenboard_rename_exclusively(int directory, const char *old_name, const char *new_name);

/// `O_PATH`: a descriptor that only names a directory, and needs search permission rather than read permission.
int tokenboard_open_path_flag(void);

/// `SO_PEERCRED`: the user at the other end of a connected Unix domain socket. Returns 0, or -1 with `errno` set.
int tokenboard_peer_user_id(int descriptor, unsigned int *user_id);

#endif
