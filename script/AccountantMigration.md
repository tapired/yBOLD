# yBOLD Accountant migration on Ethereum

VaultV3 3.0.4 rounds the fee up to shares at the pre-report price. With 80 BOLD backing 100 yBOLD, a 40 BOLD gain leaves 20 BOLD of profit after recovery. The new Accountant returns 16 BOLD, which mints 20 shares. With profit locking disabled, the vault ends at 120 BOLD backing 120 yBOLD. At other prices the Accountant rounds the fee down to keep the minted shares within the surplus. A partial recovery still blocks deposits.

## Rehearse

Use the repository's pinned submodules, Foundry and an Ethereum archive RPC in `ETH_RPC_URL`. Run from the repository root.

```sh
forge test --match-contract AccountantPpsTest --fuzz-runs 2048
forge test --match-contract AccountantMigrationTest -vv
forge script script/MigrateAccountant.s.sol:MigrateAccountant --rpc-url "$ETH_RPC_URL"
```

The tests fork block 26,720,360 and control the strategy valuation for each report. The script checks current mainnet state. Stop if any check fails and review changes to roles, fee settings, profit locking, the deposit guard or reward routing.

## Deploy and switch

1. Set up the keeper to call `forwardFees()` on the replacement after yBOLD reports and before each st-yBOLD report. Confirm this step can run even when the original Accountant has a zero balance.
2. Run the deployment script with the approved wallet and `--broadcast --verify` once reviewed. It broadcasts one contract creation. The constructor registers yBOLD, sets SMS as fee manager and fixes the original Accountant as recipient. The existing factory deploys the old code and cannot perform this migration.
3. Verify the deployed source and address against the receipt. Set `NEW_ACCOUNTANT` to that address. Rebuild the governance call using the same compiler settings and source revision.

```sh
forge script script/MigrateAccountant.s.sol:MigrateAccountant \
  --sig 'prepare(address)' "$NEW_ACCOUNTANT" --rpc-url "$ETH_RPC_URL"
```

4. Review the returned calldata for `set_accountant(NEW_ACCOUNTANT)` with zero ETH. Governance (`0x88Ba032be87d5EF1fbE87336B7090767F367BF73`) submits it to yBOLD (`0x9F4330700a36B29952869fac9b33f45EEdd8A3d8`). Use the actual deployed address. A dry run alone only predicts an address.
5. Confirm `vault.accountant()` points to the replacement. Keep the original Accountant (`0x53acEBB9470Cfc9D231075154f5dcF1586A4c6fa`) registered and its fee recipient set to st-yBOLD. Coordinate any pending one-time health check overrides with SMS, as they do not carry over.

## Verify and monitor

- The switch itself changes no balances. After full recovery, check `pricePerShare() >= 1e18` and `maxDeposit(receiver) > 0` for a valid receiver. Keep the deposit guard enabled throughout.
- Anyone can call `forwardFees()`. It sends the entire yBOLD balance to the original Accountant and does nothing on a zero balance. The authorized st-yBOLD keeper then calls `report()` to collect both old and new rewards. If forwarding is missed, submit it before the next report.
- Confirm the replacement balance clears after forwarding and the original balance clears after collection. Check st-yBOLD's yBOLD balance increased accordingly, allowing for any intervening transfers.

## Rollback

If necessary, governance can call `set_accountant(0x53acEBB9470Cfc9D231075154f5dcF1586A4c6fa)` on yBOLD after checking the original configuration. Forward any remaining replacement balance and collect it with st-yBOLD. This restores the previous fee behavior, including the recovery issue. It cannot reverse shares already minted.
