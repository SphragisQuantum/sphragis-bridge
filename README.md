# The vault

`src/SphragisVault.sol` is the contract on Robinhood Chain that takes $SPHR with a Sphragis address and never gives
it back: 2 $SPHR become 1 Sphragis coin, paid from the reserve by a release the signers sign offline.

- `SphragisVault(address token, uint256 minimum, uint256 maximum, uint256 daily, uint256 cap, uint256 closes)`, all
  immutable, with getters `token()`, `minimum()`, `maximum()`, `daily()`, `cap()`, `closes()`. Deploy values, each
  times 10^decimals: `minimum` = 2 $SPHR, `maximum` = 2,000,000 $SPHR (one deposit is one release of 1,000,000 coins,
  half the reserve's daily limit of 2,000,000), `daily` = 3,600,000 $SPHR (90% of what the reserve releases a day, so
  deposits never outrun the releases) and `cap` = 1,000,000,000 $SPHR (the reserve's 500,000,000 coins).
- The constructor refuses a token with no code, a zero `minimum`, settings out of order (`minimum` ≤ `maximum` ≤
  `daily` ≤ `cap`), a `closes` not in the future, and a `minimum` that wouldn't give more than the lowest release fee
  (335,890 units, read with the token's `decimals()`).
- `deposit(uint256 amount, bytes32 to)` pulls `amount` with `transferFrom` and emits
  `Deposit(address indexed from, bytes32 indexed to, uint256 amount)` with what the vault's balance actually grew by.
  `to` is the 32 bytes of the Sphragis address (its 64 hex characters). It refuses after `closes` (Unix seconds), a
  zero `to`, less than `minimum` or more than `maximum` arriving, a total received past `cap`, more than `daily` arriving
  in one UTC day (`block.timestamp / 1 days`), a `transferFrom` that reverts or returns false, and re-entry.
- Nothing else: no owner, no withdraw, no upgrade, no receive or fallback.

Tests (Foundry, no libraries; the cheatcodes are declared in the test itself):

    PATH=$HOME/.foundry/bin:$PATH forge test

Deploying it is in docs/launch.md.
