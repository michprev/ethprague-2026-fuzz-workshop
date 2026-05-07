# CLAUDE.md — Wake fuzzing workshop

## Project layout

This is a 55-min beginner workshop on writing fuzz tests with Wake 5.0.

- `contracts/MockToken.sol` — plain OZ ERC20, used as the vault's underlying asset.
- `contracts/Vault.sol` — share-based vault with deposit fee.
- `wake.toml` — solc 0.8.20, optimizer on, revm as the testing backend.
- `package.json` — pulls `@openzeppelin/contracts` into `node_modules/`.

`pytypes/` is generated; never edit by hand.

## Common commands

```bash
npm install                          # one-time: install OZ contracts
wake up                              # one-time: writes wake.toml + .gitignore + pytypes
wake up pytypes                      # regenerate pytypes after any .sol edit
wake up pytypes -w                   # watch mode: auto-regen on Solidity changes
wake compile                         # compile only (no pytypes)

wake test tests/<file>.py            # run a fuzz test
wake test tests/<file>.py -d         # drop into ipdb on failure
wake test tests/<file>.py -S <seed>  # reproduce a failure
wake test tests/<file>.py -P 4       # 4 parallel processes, different seeds
wake --profile test tests/...        # write cProfile output to .wake/wake.prof
```

Always run `wake up pytypes` after editing `.sol` files; the test imports stale class signatures and bytecode otherwise.

## Writing a fuzz test — minimal anatomy

```python
import logging
from collections import defaultdict

from wake.testing import *
from wake.testing.fuzzing import *

from pytypes.contracts.Vault import Vault
from pytypes.contracts.MockToken import MockToken

logger = logging.getLogger(__name__)


class VaultFuzzTest(FuzzTest):
    # type-annotated state — populated in pre_sequence
    token: MockToken
    vault: Vault
    actors: list[Account]
    shares: dict[Account, int]

    def pre_sequence(self) -> None:
        self.token = MockToken.deploy("Test Token", "TT")
        self.vault = Vault.deploy(self.token)
        self.actors = list(chain.accounts[:5])
        self.shares = defaultdict(int)

    @flow()
    def flow_deposit(self) -> None:
        sender = random.choice(self.actors)
        amount = random_int(1, 1_000_000)
        mint_erc20(self.token, sender, amount)
        self.token.approve(self.vault, amount, from_=sender)
        self.vault.deposit(amount, from_=sender)
        self.shares[sender] += amount  # mirror state

    @invariant(period=1)
    def invariant_shares(self) -> None:
        for acc, expected in self.shares.items():
            assert self.vault.balanceOf(acc) == expected


@chain.connect()
def test_vault() -> None:
    VaultFuzzTest().run(sequences_count=100, flows_count=200)
```

Lifecycle hooks available: `pre_sequence`, `pre_flow`, `post_flow`, `pre_invariants`, `pre_invariant`, `post_invariant`, `post_invariants`, `post_sequence`. State is reset by re-running `pre_sequence` between sequences.

`@flow()` decorator kwargs: `weight=100` (relative probability), `max_times=None`, `precondition=lambda self: ...` (skip flow if false). `@invariant(period=N)` runs every N flows.

## The flow recipe

A typical flow follows this 6-step pattern:

1. **Pick random inputs** — `random.choice(self.actors)`, `random_int(...)`, `random_account()`, etc.
2. **Compute expected outcome** in Python from the mirror state (e.g. expected shares, expected revert).
3. **Call the contract under `may_revert()`** — capture both success and failure paths in one block.
4. **Branch on `ex.value`** — assert the right error class on revert, assert `ex.value is None` on success.
5. **Assert events** present in `tx.events`.
6. **Update mirror state** to match what the contract just did, then `logger.info(...)`.

Returning a string from a flow is a no-op for assertions but useful as a "skipped because" marker:

```python
@flow()
def flow_withdraw(self) -> str | None:
    candidates = [a for a in self.actors if self.shares[a] > 0]
    if not candidates:
        return "no holders"
    ...
```

## Revert handling

Use `may_revert(...)` when the call may or may not revert and you want to branch; use `must_revert(...)` when the call must revert.

```python
with may_revert() as ex:
    tx = self.vault.deposit(amount, from_=sender)

if expected_shares == 0:
    assert ex.value == Vault.ZeroAmount()
    return "would mint zero shares"
assert ex.value is None    # reached only on success

# on success, tx is bound and tx.events / tx.return_value are usable
assert Vault.Deposit(user=sender.address, assets=amount, shares=expected_shares) in tx.events
```

Both context managers accept:

- nothing (any `RevertError`),
- a class (`Error`, `Panic`, or a generated error type — matches any instance),
- an instance (`Vault.ZeroAmount()`, `Error("msg")`, `Panic(PanicCodeEnum.UNDERFLOW_OVERFLOW)`) — must match exactly,
- a tuple/list mixing the above,
- a bare `str` or `PanicCodeEnum` shorthand.

`ex.value` is `None` on success, otherwise the error instance. The failed transaction (if any) is at `ex.value.tx` — useful for `ex.value.tx.call_trace` or `ex.value.tx.console_logs`.

The "precondition branch" idiom: compute in Python whether the call should revert, then assert the matching outcome:

```python
if balance < amount:
    assert ex.value == Vault.InsufficientShares()
    return
assert ex.value is None
```

## Reproducibility rules

The fuzzer uses a single seeded RNG. Two things break determinism:

- **Never `import random` from stdlib.** Wake exports its own seeded `random` in `wake.testing` — use that. `from wake.testing import *` already brings it in.
- **Never use Python `set`.** Iteration order is unstable across runs even with the same seed. Use `OrderedSet` from the `ordered_set` package, or use a `list` / `dict`.

When a test fails, Wake prints the seed. Pass it back with `-S <seed>` to reproduce exactly.

## Useful APIs

**Random data (from `wake.testing.fuzzing`):**

- `random_account(lower_bound=0, upper_bound=None, predicate=None, chain=chain)` — picks from `chain.accounts`.
- `random_address(zero_address_prob=0)` — never zero by default.
- `random_int(min, max, min_prob=..., max_prob=..., zero_prob=..., edge_values_prob=...)` — bias toward edges if you want.
- `random_bool(true_prob=0.5)`.
- `random_string(min, max, alphabet=string.printable, predicate=None)`.
- `random_bytes(min, max=None, predicate=None)` — exactly `min` bytes if `max` omitted.

Flow argument auto-generation: type-annotate flow params with `uint`, `uint8..256`, `int...`, `bytes`, `bytes1..32`, `bool`, `str`, `Address`, any `Enum` or `dataclass`, or `List[...]`/`List1[...]`..`List32[...]`. Wake fills them randomly.

**Chain (`from wake.testing import chain`):**

- `chain.accounts` — list of pre-funded `Account`s with known keys.
- `chain.mine()`, `chain.mine_many(n)` — advance blocks; `mine(lambda t: t + 60)` to set timestamp.
- `chain.set_next_block_timestamp(...)`, `chain.set_next_block_base_fee_per_gas(...)`.
- `chain.snapshot()` / `chain.revert(snap_id)` / `with chain.snapshot_and_revert(): ...`.
- `chain.change_automine(False)` — context manager to batch txs into one block (use `confirmations=0, gas_limit="auto"` on each tx, then `chain.mine()`).
- `chain.set_default_accounts(acc)` or `chain.default_tx_account = acc`.
- `chain.connect()` — context manager / decorator that boots Anvil. Required around every `FuzzTest.run()` call site.

**Account:**

- `acc.address`, `acc.balance`, `acc.nonce`, `acc.code`, `acc.label`, `acc.private_key`.
- `balance`, `code`, `label`, `nonce` are assignable; `nonce` only increments.
- `acc.transact(...)`, `acc.call(...)`, `acc.estimate(...)`, `acc.access_list(...)` for low-level.
- `Account.from_key(...)`, `Account.from_mnemonic(...)`, `Account.new()` — accounts not in `chain.accounts` work but are slower (per `performance-considerations.md`).
- `acc.sign(bytes)`, `acc.sign_structured(struct, domain=Eip712Domain(...))`, `acc.sign_hash(hash)`.

**Helpers (from `wake.testing`):**

- `mint_erc20(token, to, amount)`, `burn_erc20(token, from_, amount)` — heuristic-based; pass `balance_slot=`/`total_supply_slot=` if needed.
- `read_storage_variable(contract, "name", keys=[...])`, `write_storage_variable(...)`.
- `keccak256(bytes)`.
- `Abi.encode(types, values)`, `Abi.encode_packed(...)`, `Abi.encode_with_selector(sel, types, values)`, `Abi.encode_with_signature("foo(uint256)", types, values)`, `Abi.encode_call(Counter.setCount, [100])`, `Abi.decode(types, data)`.
- `get_create_address(deployer, nonce)`, `get_create2_address_from_code(deployer, salt, code)`, `get_create2_address_from_hash(deployer, salt, code_hash)`.
- `get_logic_contract(proxy_account)`.
- `on_revert(handler)` decorator — handler is called with the `RevertError`.

**Transaction object** (returned from any non-call request):

- `tx.events` — list of typed event dataclasses; assert with `Vault.Deposit(...) in tx.events`.
- `tx.raw_events` — `UnknownEvent` instances; faster than `tx.events`.
- `tx.return_value` — Solidity return value (raises `tx.error` if reverted).
- `tx.error` — `RevertError` instance or `None` (only relevant if `confirmations=0`).
- `tx.call_trace` — pretty-printable trace; use sparingly, it's slow.
- `tx.console_logs` — list of `console.log` strings; works for failed txs too.
- `tx.status`, `tx.gas_used`, `tx.from_`, `tx.to`, `tx.block`, `tx.tx_hash`, `tx.value`.

Most properties trigger an implicit `wait()` on the tx.

## Pytypes layout

- `contracts/Foo.sol` containing `contract Bar` → `pytypes/contracts/Foo.py` exporting `class Bar`.
- Public/external Solidity functions become Python methods on the contract class. Public state vars get auto-generated getter methods (e.g. `vault.totalShares()`).
- `Bar.deploy(*ctor_args, from_=..., value=..., gas_limit=..., ...)` returns an instance bound to the deployed address.
- Constructing `Bar(address)` rebinds the ABI to an existing address (useful through proxies).
- Custom errors → dataclasses inheriting `RevertError` (compare with `==`, e.g. `ex.value == Vault.ZeroAmount()`).
- Events → dataclasses (compare with `==` or use `in tx.events`).
- View/pure functions default to `request_type="call"` (return value, no tx). Non-view default to `request_type="tx"` (returns a `Transaction` whose `.return_value` you can read). Override with `request_type="call"|"tx"|"estimate"|"access_list"`.
- `Bar.get_creation_code()` returns init bytecode. `Bar.someMethod.selector` returns the 4-byte selector.
- **Regenerate after every Solidity edit:** `wake up pytypes`.

## Events and errors

```python
# events
tx = vault.deposit(100, from_=alice)
assert Vault.Deposit(user=alice.address, assets=100, shares=100) in tx.events

# user-defined errors (custom error in Solidity)
with may_revert(Vault.InsufficientShares) as ex:
    vault.withdraw(huge_amount, from_=alice)
assert ex.value == Vault.InsufficientShares()

# require/revert with string
with must_revert(Error("not owner")):
    contract.adminAction(from_=stranger)

# Solidity panics (assert / overflow / div-by-zero / oob / pop empty / ...)
with may_revert(Panic(PanicCodeEnum.UNDERFLOW_OVERFLOW)) as ex:
    counter.decrement()
```

`PanicCodeEnum` members: `GENERIC`, `ASSERT_FAIL`, `UNDERFLOW_OVERFLOW`, `DIVISION_MODULO_BY_ZERO`, `INVALID_CONVERSION_TO_ENUM`, `ACCESS_TO_INCORRECTLY_ENCODED_STORAGE_BYTE_ARRAY`, `POP_EMPTY_ARRAY`, `INDEX_ACCESS_OUT_OF_BOUNDS`, `TOO_MUCH_MEMORY_ALLOCATED`, `INVALID_INTERNAL_FUNCTION_CALL`.

`pytypes` are not generated for unused events/errors — if you reference one and get an `AttributeError`, the source has to mention it somewhere reachable.

## Debugging

- **Reproduce:** `wake test <path> -S <seed>`. Multiple `-S` flags allowed for `-P` runs.
- **Drop into ipdb on failure:** add `-d`. Inside ipdb you can call contracts, inspect `chain.blocks`, evaluate any expression. `c` continue, `n` next, `l` list, `up`/`down` move stack, `q` quit.
- **Manual breakpoint:** `breakpoint()` anywhere in test code (not supported under `-P`).
- **Trace a failed tx:** `print(ex.value.tx.call_trace)` from a `may_revert` block, or use `@on_revert(handler)` where `handler(e)` does `print(e.tx.call_trace)`.
- **`console.log` from Solidity:** `import "wake/console.sol";` then `console.log(...)`. Read with `tx.console_logs` (works on reverted txs too).
- **UnknownRevertError(data=b''):** usually failed ABI decode, contract size > 24576 bytes, or `PUSH0` on a pre-Shanghai EVM. Print the call trace to localize.

## Pitfalls / gotchas

- **Forgot `wake up pytypes` after `.sol` edits** → tests fail with stale class signatures or missing attributes. Run it after every Solidity change.
- **Name mangling in pytypes:** Solidity identifiers that collide with Python keywords get a trailing underscore — e.g. an event field named `from` becomes `from_`, a type named `class` becomes `class_`. Overloaded functions get suffixed too: two `foo(...)` overloads land as `foo` and `foo_`.
- **Don't `import random`** — use the one re-exported from `wake.testing`. Same goes for `set` (use `OrderedSet`).
- **Don't compare `Account` from one chain with `Account` from another.** Use `.address` to bypass.
- **`Account.balance` and `Account.nonce` are assignable** (nonce only increments). Useful for setup.
- **Sending a tx from a contract account works**, but the contract behaves as if it had no code during that tx — caveat noted in `interacting-with-contracts.md`.
- **Performance:** prefer `chain.accounts` over `Account.new()` / `from_key`; prefer `tx.raw_events` over `tx.events`; avoid `tx.call_trace` and `tx.console_logs` in hot paths. Anvil + WebSockets is fastest.
- **Stale `automine=False`:** if a manually-disabled automine isn't re-enabled before a chain ends a session, the next test sees a frozen chain. Always use `with chain.change_automine(False):` or the decorator form.
- **`wake test -P` (multiprocess) doesn't support `breakpoint()`.** It also redirects per-process stdout/stderr to `.wake/logs/testing/`. Use `--attach-first` to surface process-0 output.
- **Solidity contract size limit (24576 bytes)** and Shanghai initcode limit (49152) — if a deploy `UnknownRevertError`s with no red cross or a test freezes with no timeout, check the compile warnings.
- **`pytypes` for unused events/errors are NOT generated.** If you reference an event/error that's defined but never emitted/reverted in the source, the dataclass may be missing.

## Verify before relying on

- The exact name of `Vault.totalShares()` getter in this repo — the auto-generated getters depend on solc version. If autocomplete disagrees, open `pytypes/contracts/Vault.py`.
- `chain.accounts` default count — Wake's default is project-config dependent. If you need more accounts, set `accounts=N` in `@chain.connect(accounts=N)`.
- `wake test -P` interaction with `breakpoint()` and the multiprocess seed-printing format — current docs state breakpoints are unsupported under `-P`; double-check on the installed Wake version if you depend on it.
