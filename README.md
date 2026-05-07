# Beyond Unit Tests: Beginner Fuzzing with Wake 5.0

Workshop materials for a 55-minute hands-on session on manually guided fuzzing with Wake 5.0.

## Prerequisites

Bring a laptop with:

- **Python 3.10+**
- **Node.js 18+** (only used for OpenZeppelin install)
- **Wake 5.0** — `pip install eth-wake==5.0.0rc2`

Then clone and bootstrap this repo:

```bash
git clone <this repo>
cd wake-fuzz-workshop
pnpm install --ignore-scripts    # pulls @openzeppelin/contracts
wake up pytypes                  # compiles contracts and generates Python types
```

## What's in here

```
contracts/
    MockToken.sol      # plain ERC20, used as the vault's underlying asset
    Vault.sol          # share-based vault with deposit fee
```

## Further reading

- [Introducing Manually Guided Fuzzing](https://ackee.xyz/blog/introducing-manually-guided-fuzzing-a-new-approach-in-smart-contract-testing/)
- [A Beginner's Guide to Manually Guided Fuzzing](https://ackee.xyz/blog/a-beginners-guide-to-manually-guided-fuzzing/)
- [Wake documentation](https://ackee.xyz/wake/docs/latest/)
