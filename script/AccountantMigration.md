# yBOLD Accountant migration on Ethereum

VaultV3 3.0.4 rounds the fee up to shares at the pre-report price. With 80 BOLD backing 100 yBOLD, a 40 BOLD gain leaves 20 BOLD of profit after recovery. The new Accountant returns 16 BOLD, which mints 20 shares. With profit locking disabled, the vault ends at 120 BOLD backing 120 yBOLD. At other prices the Accountant rounds the fee down to keep the minted shares within the surplus. A partial recovery still blocks deposits.

## Rehearse

Use the repository's pinned submodules, Foundry and an Ethereum archive RPC in `ETH_RPC_URL`. Run from the repository root.

```sh
forge test --match-contract AccountantPpsTest --fuzz-runs 2048
forge test --match-contract AccountantMigrationTest -vv
forge script script/DeployYBoldAccountant.s.sol:DeployYBoldAccountant --rpc-url "$ETH_RPC_URL"
```

The tests fork block 26,720,360 and control the strategy valuation for each report. The script checks current mainnet state. Stop if any check fails and review changes to roles, fee settings, profit locking, the deposit guard or reward routing.

## Deploy with Foundry

1. Review the rehearsal, then run the deployment script with the approved deployer and `--broadcast --verify`. The only broadcast transaction creates `YBoldAccountant`. The constructor registers yBOLD, sets SMS as fee manager, fixes the original Accountant as recipient, and sets max gain to 0 and max loss to 10,000 bps. No separate setup transaction is needed. Deployment leaves the vault unchanged.
2. Take `NEW_ACCOUNTANT` from the confirmed receipt. Verify the source and compare the runtime code hash to the reviewed build. A simulated address is only a prediction. Recheck the deployment with the same source and compiler settings.

```sh
forge script script/DeployYBoldAccountant.s.sol:DeployYBoldAccountant \
  --sig 'validate(address)' "$NEW_ACCOUNTANT" --rpc-url "$ETH_RPC_URL"
```

## Switch with RoboWoofy

On Ethereum the yChad Safe (`0xFEB4acf3df3cDEA7399794D0869ef76A6EfAff52`) can schedule and execute operations on Yearn's timelock (`0x88Ba032be87d5EF1fbE87336B7090767F367BF73`). The timelock holds the vault's `ACCOUNTANT_MANAGER` role. Each Safe transaction targets the timelock. Its batch contains one zero-ETH call to yBOLD, `set_accountant(NEW_ACCOUNTANT)`.

1. In a reviewed `chief-multisig-officer` PR, place [the Python module](robowoofy/ybold_accountant.py) in `scripts/ybold_accountant.py`. Replace the zero address with the verified deployment. Check the pinned runtime hash against the reviewed artifact. Recheck any differences before proceeding.
2. Dry-run the scheduling function with the comment below. The existing `create_timelock_batch` helper reads the delay, schedules the operation, simulates execution on a fork snapshot and reverts the snapshot. Check the target, payload, zero value, zero predecessor, zero salt and operation ID.

```text
/robowoofy file=ybold_accountant fn=schedule_ybold_accountant network=eth send=false
```

3. After review, use the normal RoboWoofy proposal process. Record the operation ID and ready timestamp after the Safe executes the scheduling transaction on-chain. The delay was seven days at block 26,720,614. The clock starts when the scheduling transaction is mined.
4. Before execution, enable the keeper's `forwardFees()` step even when the original Accountant has a zero balance. Confirm SMS has no outstanding one-time health check overrides to recreate. Re-run the deployment validation. Use the same reviewed Python module and address for the execution PR.
5. Once the operation is ready, dry-run the execution function below. Compare its operation ID to the schedule, review and propose through RoboWoofy. If any configuration has changed, stop and review before signing.

```text
/robowoofy file=ybold_accountant fn=execute_ybold_accountant network=eth send=false
```

6. After execution, confirm `vault.accountant()` points to the replacement. Keep the original Accountant (`0x53acEBB9470Cfc9D231075154f5dcF1586A4c6fa`) registered with st-yBOLD as its recipient.

## Verify and monitor

- The switch itself changes no balances. After full recovery, check `pricePerShare() >= 1e18` and `maxDeposit(receiver) > 0` for a valid receiver. Keep the deposit guard enabled throughout.
- Anyone can call `forwardFees()`. It sends the entire yBOLD balance to the original Accountant and does nothing on a zero balance. The authorized st-yBOLD keeper then calls `report()` to collect both old and new rewards. If forwarding is missed, submit it before the next report.
- Confirm the replacement balance clears after forwarding and the original balance clears after collection. Check st-yBOLD's yBOLD balance increased accordingly, allowing for any intervening transfers.

## Rollback

A rollback also requires a new timelock schedule and delayed execution. After verifying the original configuration, prepare a separate reviewed batch for `set_accountant(0x53acEBB9470Cfc9D231075154f5dcF1586A4c6fa)` on yBOLD. Forward any remaining replacement balance and collect it with st-yBOLD. This restores the previous fee behavior, including the recovery issue. It cannot reverse shares already minted.
