package pty_test

// The tests are Linux's (pty_test_linux.odin: they read /proc and wait on pidfds). Elsewhere the package holds none, so
// that a check for another system (run_tests -check:<target>) still has a package to compile.
