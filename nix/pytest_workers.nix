# How many workers `pytest -n auto` starts, shared by the Home Manager module and nix/checks.nix.
# Up to three agent lanes run test suites at once; 3 workers each keeps them within the MacBook Pro's
# 10 cores instead of starting 10 workers per lane (Issue #586).
{
  envName = "PYTEST_XDIST_AUTO_NUM_WORKERS";
  envValue = "3";
}
