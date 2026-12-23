# Deployment ceremony UI

**Both mainnet [periodic replacements](#mainnet-periodic-replacement) are finalized.**
Use the updated [Ethereum](../docs/operations/ethereum-v2.5.12.md) and
[Plasma](../docs/operations/plasma-v2.5.12.md) packages for Foundation activation.
Discard the original activation JSON and ZIP.

The v2.5.12 release uses one build for all four networks. Labs deploys four
groups of contracts, checks all 17 runtimes and approves the two new factories for
shared KYC. On **Mainnets** the Foundation activates v2.5 in its existing Safe.
On **Testnets** Labs also handles registration through the owner helper.
The [developer console](#developer-console) remains available for individual
plans and prebuilt Safe bundles.

| Network | Existing authority | What changes |
| --- | --- | --- |
| Ethereum | Foundation Safe | Keep the v1 controller factory and v1 wrapper routing. Replace the v2 factory after cutover. |
| Plasma mainnet | Foundation Safe | No v1 wrapper routing. Replace the v2 factory after cutover. |
| Sepolia | MockArchControllerOwner v2 | Keep the v2.5.10 pair and earlier registrations. Retain the v1 wrapper route. |
| Plasma testnet | Previous owner helper | Move the ArchController and SphereX roles to MockArchControllerOwner v2. Keep the previous factory. |

The Foundation Safe already owns both mainnet ArchControllers. The new
[hooks factories](../src/HooksFactoryBase.sol) and
[borrower identity registry](../src/WildcatBorrowerIdentityRegistry.sol)
check the current ArchController owner for administrative calls. Factory
SphereX engine changes go through that chain's ArchController. Deployment
grants no additional authority. No mainnet ownership transfer or SphereX
migration is required. Both factories start with a 500 bps protocol fee and
zero origination fee for each template on every network.

The planned Labs deployer on all four chains is
`0xCa7007a75296b532Ce1606d9e130eAa849800Ca7`. This account also administers
the KYC registry and role provider factory. Use **Connect wallet** with Frame.
Never paste this key. The mainnet rehearsal uses this address on the local fork.

## Rehearse locally

Use the [pinned Node toolchain](../CONTRIBUTING.md#javascript-toolchain) and
the Anvil version in [`.foundry-version`](../.foundry-version). From `deploy-ui/`:

```sh
npm ci --ignore-scripts
npm run rehearse
```

Open [the local rehearsal](http://127.0.0.1:5199) and check for the gold
**Local rehearsal** banner. Continue past the briefing, choose a network and
select **Use rehearsal wallet**. No wallet connection, funds or keys are needed.

- On a mainnet fork, deploy, simulate KYC approvals and export the handoff.
  Confirm that Labs has staged the release, then choose **Verify registration
  batch** to rehearse the Foundation steps below.
- On the testnet forks, follow the Labs steps below. The fork supplies each
  account. **Advance fork past the delay** moves the local clock forward on
  Plasma testnet.
- **Restart this rehearsal** discards that network's fork. Ctrl+C stops the
  server and its Anvil processes. Rehearsal records only work in the same
  session. Keep live records separately.

The command starts each [Anvil fork](https://www.getfoundry.sh/reference/anvil/anvil)
on demand at the [pinned block](src/foundation/forks.json). For a final check
against fresh state, stop the server and run `npm run rehearse -- --latest`.
The first connection to each network selects its block. Override upstream
endpoints with `MAINNET_RPC_URL`, `PLASMA_RPC_URL`, `SEPOLIA_RPC_URL` or
`PLASMA_TESTNET_RPC_URL` in the launch environment. Use archive RPCs for
pinned rehearsals. Only the loopback server needs the URLs. The browser
can contact only the rehearsal origin. The fork retains the original chain
ID to exercise the live plan, so never point a real wallet at it.

### Rehearse the Foundation handoff

1. **Import.** Practice the file exchange with **Download rehearsal file**
   and **Import rehearsal file**, or choose **Import prepared batch**. The
   practice file identifies this session and batch. It contains no executable
   calls and cannot be imported into Safe.
2. **Propose.** Check the network, Safe, nonce and all 12 calls. Choose an
   owner and **Propose and sign** to start at 1 of 3. An authorized non-owner
   can **Propose without signing**, starting at 0 of 3.
3. **Confirm.** Switch roles and check the same Safe transaction hash for
   each owner. Choose **Confirm signature** until three different owners
   have confirmed. Reopening the tab restores the proposal and reads the
   current confirmations from the fork.
4. **Execute.** Choose the owner paying gas and **Execute on fork**. The
   third owner can also choose **Confirm and execute**. Check the receipt,
   new Safe nonce and registration status. Confirm the simulated production
   switch, then repeat the steps for retirement with two calls and three
   fresh approvals.

The browser simulates the proposal queue and proposer permissions. It never
contacts Safe's transaction service. Each simulated signature records an
[`approveHash`](https://docs.safe.global/reference-smart-account/signatures/approveHash)
on the fork in place of an offchain wallet signature. The forked Safe checks
the approvals and runs the entire batch in one
[`execTransaction`](https://docs.safe.global/reference-smart-account/transactions/execTransaction).
The ceremony checks the Safe success event, nonce and resulting protocol state.

To practice returning later, close the tab and reopen the local rehearsal
in the same browser. It returns to the current step, including a pending Safe
queue. Confirm the simulated Labs milestone again on that screen to continue.
Keep the server and that fork running. Resetting the fork or restarting the
server invalidates the rehearsal receipts.

## Live release

From `deploy-ui/`, run `npm ci --ignore-scripts` and:

```sh
npm run build:foundation
npm exec -- vite preview --mode foundation --host 127.0.0.1 --port 5198 --strictPort
```

[Port 5198](http://127.0.0.1:5198) can submit real transactions. Check
the release hash independently. The wallet RPC must support large payloads
and return revert data for Safe simulations.

### Vercel preview

Use a private, neutrally named project with root `deploy-ui` and [Node
24.x](https://vercel.com/docs/functions/runtimes/node-js/node-js-versions).
Enable [Vercel Authentication](https://vercel.com/docs/deployment-protection/methods-to-protect-deployments/vercel-authentication)
before sharing the link. Protect every deployment URL, including any aliases.
Check the URL in a signed-out browser and confirm that the sign-in page
appears before any ceremony content. The neutral tab title and no-index
headers do not enforce access control.

**No project environment variables are required.** Leave `CEREMONY_PACKAGE`
unset. Never add wallet keys, authenticated RPC URLs or explorer credentials.
[vercel.json](vercel.json) builds `npm run build:foundation` into `dist`.
Vercel controls the Node patch level and npm version. Its install command
uses `npm ci --ignore-scripts --engine-strict=false` with the committed
lockfile. Local installs retain the exact toolchain requirements.

### Labs testnets

Choose **Testnets** and **Connect wallet**. Use Frame Companion or another
injected wallet with the correct testnet selected. The site checks the chain
and required account before each send. A single button starts each sequence.
Confirm each transaction in the wallet. Keep the same browser and URL when
switching accounts. Never paste either executor key.

| Account | Address |
| --- | --- |
| Previous executor | `0xca732651410E915090d7A7D889A1E44eF4575fcE` |
| Labs executor and shared KYC administrator | `0xCa7007a75296b532Ce1606d9e130eAa849800Ca7` |

**Sepolia** already has the v2 authority helper. Use the Labs executor for
**Deploy contracts**. The 18 prompts cover four deployments, two KYC approvals
and 12 registration and configuration calls in that order. Ten owner calls go through the helper. Both
factories register themselves directly. The KYC administrator approves each
factory in the existing shared provider factory. Keep earlier generations
registered and indexed. Use the shared [KYC addresses](../deployments/sepolia/kyc-v2.json),
including the registry for the new sentinel.

On Sepolia, [Glamsterdam](https://eips.ethereum.org/EIPS/eip-8037) charges
separately for creating state. The review screen estimates the remaining
deployment groups through the connected wallet. Before each deployment the
ceremony adds 10% to a fresh estimate and stops if that exceeds either the
latest block gas limit or 200 million gas. Setup calls and other networks
keep the 16,777,216 limit. If the wallet RPC caps large simulations, select
a Sepolia endpoint that supports the full request, such as
`https://rpc.hinterlight.net/11155111`, and choose **Recheck network**.

**Plasma testnet** starts with the older helper. Allow for both wallets on
the first run. The ceremony resumes at the first unfinished step.

1. Use the previous executor for **Start ownership transfer**. Five transactions
   deploy and verify the replacement `MockArchControllerOwner`, reclaim controller
   ownership, transfer it to the helper and initiate both SphereX transfers.
   Finish these prompts before changing accounts. If interrupted, resume with
   the displayed account. The controller temporarily belongs to the previous
   executor between calls two and three.
2. Switch to the Labs executor, choose **Recheck network**, then **Accept
   controller roles**. Two prompts transfer controller administration and
   operator rights to the new helper.
3. Choose **Deploy contracts** for the same 18 transactions as Sepolia. Once
   registration is verified, save the deployment record and choose **Export addresses
   and start blocks**. Use that handoff to prepare indexing while the engine
   admin transfer is pending. The handoff includes the replacement helper
   address for the SDK. The UI does not publish a subgraph or change the SDK.
4. After the displayed deadline, choose **Recheck network** and **Finish
   SphereX transfer**. Three prompts accept the engine admin role, grant
   the helper operator rights and remove the previous executor's direct
   operator role. Both executors remain authorized through the helper.
   Save the final deployment evidence.

A first Plasma testnet run has 28 prompts, five for the previous executor
and 23 for Labs. The one-hour delay runs from the engine transfer request.
Either testnet can resume after a declined prompt. Choose **Recheck network**
or reconnect, then confirm the unfinished calls. There is no automated
testnet retirement.

### Labs deployment on each mainnet

After receiving approval to pre-deploy, use the Labs wallet above for both
deployment and KYC approvals. Foundation owners sign in Safe. They do not
need to connect their wallets to this ceremony.

**Connect wallet** is the default. Check the connected address, network and
gas estimate, then select **Deploy contracts**. Confirm each of the four
transactions in your wallet.

**Use a private key** is only for an alternate, gas-only deployment wallet.
Changing the deployer changes all 17 addresses. Prefer a local copy of
the reviewed build for this option. A hosted page, a browser extension or a
clipboard manager can read a pasted key. Use a dedicated wallet funded only
for deployment gas. Never enter a Safe owner key, an administrator key or a
recovery phrase. Open the page directly over HTTPS or localhost.

1. Paste the deployment key and choose **Review deployment**. The field
   clears. Confirm the address, network, balance, gas estimate and maximum
   total fee for the remaining transactions.
2. **Sign and deploy** authorizes the remaining groups in order. Each group
   must pass verification before the next one is sent. The fee ceiling uses
   twice the reviewed gas price and at most 16,777,216 gas per group.
3. **Forget key** ends the signing session. **Stop signing** prevents further
   signatures. Transactions already submitted can still settle.

The browser transfers the key to a dedicated worker running
[viem](https://viem.sh/docs/accounts/local/privateKeyToAccount). The worker
rebuilds the release transactions, signs only the selected deployment batches
and exits on completion, failure, reset, leaving the page or three minutes
idle before deployment. The application never saves the key in the deployment
record or browser storage. Clearing the field does not clear the clipboard.
Public [RPC endpoints](src/foundation/endpoints.ts) receive the account
address, chain queries and signed transactions. Record review works without
entering a private key.

### Mainnet periodic replacement

Labs sent one additional transaction on Ethereum and one on Plasma.
Each stored the new `PeriodicTermHooks` creation code with a 24-hour minimum
period and an eight-hour minimum window. Both factories will select that store
when the Foundation executes activation. Keep the four original transactions
and both KYC approvals. Leave the original store unused. Both testnets retain
the six-minute period and one-minute window minimums.

To recheck the completed deployments, use Node 24.21.0 and the
[deploy build](#review-and-reproduce). Run from `deploy-ui` without a signer.

```sh
npm run verify:deployment -- ../deployments/mainnet/v2.5.12/wildcat-v2.5.12-ethereum-periodic-record.json
npm run verify:deployment -- ../deployments/plasma-mainnet/v2.5.12/wildcat-v2.5.12-plasma-periodic-record.json
```

To rebuild a missing Foundation package before activation, use the replacement
receipt on the corresponding chain. Do not repeat the deployment with `--send`.
The script reads the original record from each finalized evidence ZIP in
`deployments/<network>/ceremony-evidence/` and preserves existing output folders.

```sh
npm run periodic -- ethereum --receipt 0xb5127bc3772d30e6a034ac97149c6d6423fc29e1b9047333dda5afa2c5a05432
npm run periodic -- plasma --receipt 0xa61169840aac4eb325e028af35b61ba545d5ef3f90d32ec5bd1ea1221deed4af
```

The checks validate seven receipts and all 18 runtimes, then simulate
activation. The script writes a new folder per chain under
`~/Downloads/Wildcat-v2.5.12-{Ethereum,Plasma}-Periodic/`. Check the files
with `shasum -a 256 -c SHA256SUMS` from that folder. Use the updated Labs
handoff for indexing and keep the updated record for post-activation review.
Only calls 5 and 11 in the 12-call batch change. Check for any prior Safe
proposal before sharing the new Foundation ZIP. Retirement stays separate.

### Mainnet handoff per network

1. **Labs pre-deploys.** After all 17 bytecode checks pass, choose
   **Save deployment evidence** and **Export addresses and start blocks**.
   Share the inventory with engineering.
   Use the original KYC deployment blocks for the existing registry and policy
   factory. The new addresses alone do not enable market creation.
2. **Labs approves KYC access.** Keep the Labs account connected and
   choose **Approve KYC access**. Confirm one `setHooksFactory(factory, true)` per missing
   approval through the connected wallet. The record lists both calls under
   `kycApprovals`. Save updated evidence and [publish the sources](#evidence-and-explorer-verification).
   Existing policies stay in place. Borrower-specific hooks authorizations
   require actual instances.
3. **Labs [replaces the periodic store](#mainnet-periodic-replacement) and stages the release.**
   Sync a parallel subgraph with existing history
   and the new sources. Stage the SDK and app against it. Keep production on
   the previous stack. Confirm preparation and send only the new Foundation ZIP.
   Reviewers can load the record and use **Check a Safe file** to verify the
   exact JSON independently. The ceremony never submits a proposal.
4. **The Foundation activates v2.5.** An owner or [authorized proposer](https://help.safe.global/articles/1671337645-proposers)
   imports the registration JSON into [Safe Transaction Builder](https://help.safe.global/articles/4180673514-transaction-builder)
   for the displayed Safe and network. Propose all 12 calls as one batch.
   Three of five owners approve, then execute. Only successful execution
   enables market creation. Choose **Recheck network** to verify the result.
5. **Labs switches production, then the Foundation retires v2.** Check the
   indexer has passed the activation block and recorded six template
   registrations, both wrapper approvals and both KYC approvals. Switch the SDK
   and app, verify both market types and confirm the rollout. Download the
   two-call retirement batch. Three owners approve a separate Safe transaction.
   Execute and recheck. This removes the superseded v2 factory's controller
   and controller-factory registrations. Existing markets stay active.

The two confirmations are manual, per network. The ceremony verifies onchain
state. It cannot verify which builds Labs has staged or switched to production.
If a factory is already registered and lacks KYC access, review the cause with
the administrator before approving it. A previously recorded approval that
no longer holds requires investigation.

### Return for retirement

Retirement can wait until Labs confirms the cutover, even if that takes days.
Reopen the same site in the same browser. The ceremony checks registration
and opens retirement when v2.5 is active. To switch deployments, use
**Change wallet or network**, then **Back to overview**. The overview also
has retirement links for saved mainnets. Check the deployment address when
choosing between records.

For another browser, choose **Copy retirement link** during activation or
after registration. Save the link and the deployment record for each network.
The link identifies the release, deployment and public receipts. Anyone with
access to the site can open it without a wallet. The ceremony rechecks the
receipts, contracts and registrations before offering the retirement batch.
It asks for fresh confirmation of the production switch on every visit.
If registration is pending, recheck after the Safe executes it. If retirement
has already executed, the ceremony shows **Rollout complete**.

### Evidence and explorer verification

Choose **Save deployment evidence** after the last wallet prompt. Expect seven
receipts per mainnet including the replacement, 18 on Sepolia and 28 for a full Plasma testnet
migration. A `-partial-evidence.json` file only has the transactions recorded so far.
Save the final export separately. It includes the resumable record, addresses,
start blocks, wallet receipts with logs and actual runtime hashes. The browser
does not contact an explorer. **Save deployment record** remains available
during a partial run.

Run the verifier locally from the reviewed checkout with the protocol root
dependencies, submodules, deploy artifacts and `zip` installed. Before the
ceremony, run the [reproduction steps](#review-and-reproduce), then from
`deploy-ui/` check the compiler inputs without any network requests.

```sh
npm run verify:deployment -- --prepare
```

After deployment, use the actual download path. For Sepolia change
`ethereum` to `sepolia`. The first command rechecks the live chain and saves
an archive. The second also publishes sources through [Etherscan V2](https://docs.etherscan.io/api-reference/endpoint/verifysourcecode).
Supply `ETHERSCAN_API_KEY` in the local shell only for publication. Neither
command needs a signer. Override the public read endpoint with the applicable
`MAINNET_RPC_URL`, `SEPOLIA_RPC_URL`, `PLASMA_RPC_URL` or `PLASMA_TESTNET_RPC_URL`.

```sh
file="$HOME/Downloads/wildcat-v2.5.12-ethereum-evidence.json"
npm run verify:deployment -- "$file"
npm run verify:deployment -- "$file" --publish
```

The CLI rejects rehearsal exports. It reconstructs the plan and checks
transactions, creation events, bytecode and bindings before submitting
anything. It uses the deploy profile's Solidity Standard JSON inputs and
the actual constructor arguments. Ten contracts have ordinary Solidity
runtimes. The verifier checks [creation-code stores](../docs/operations/deployment.md#stored-creation-code)
byte for byte and records them separately from source listings. Each mainnet
has eight including the superseded store. Each testnet has seven.
Plasma testnet also verifies the replacement owner helper.

Run one publisher per deployment. It skips existing exact listings, submits
missing contracts one at a time and saves each job ID in `explorer.json`.
It checks the [queued jobs](https://docs.etherscan.io/api-reference/endpoint/checkverifystatus)
in rounds, waiting 10, 20 and then 30 seconds between rounds. A slow job
can stay queued while other contracts finish. Only a direct
[source listing](https://docs.etherscan.io/api-reference/endpoint/getsourcecode)
with matching contract name, compiler and constructor arguments counts.

If interrupted or still pending after 60 rounds, rerun the same `--publish`
command with the same export and output directory. Keep the unpacked run
directories until verification finishes. The verifier reads matching job IDs
from those directories and rechecks the live listings. Never redeploy to
retry source verification.

Each run creates a timestamped directory, ZIP and SHA-256 file in
`deployments/<network>/ceremony-evidence/`. Use `--out DIRECTORY` for another
location. Keep the ZIP and checksum together. Check `explorer.json` for
unfinished listings and `evidence.json` for unrecorded wallet calls.
Check `finality.json` and rerun after finality if necessary. Each archive
reflects that run only. Keep the published archive when running a later
receipt-only check.

After each Foundation round, include the mined execution transaction hash
with `--activation` or `--retirement`. Include both for the final archive.
These options check direct Safe executions against the exact batch, confirm
the Safe success event and save the receipts in `safe-executions.json`.
Queue hashes and signatures alone cannot establish execution.

### Resume a deployment

Reload a tab to return to its deployment. A new tab opens the most recent
visit in this browser. An explicit retirement link takes priority. The
ceremony checks the recorded receipts and current contracts before showing
the next step. It never resumes signing or sending automatically. Live Safe
proposals and signatures stay in Safe. If using a testnet, select that
network in your wallet before resuming.

To resume on another device or site, expand **Resume or review an existing
deployment** on the network selection screen and choose **Load deployment
record**. Select the latest record or evidence file. Use the same deployment
address. You can change signing methods.

The browser saves each submitted hash
before waiting for the receipt. A pending, replaced or missing receipt blocks
further sends. Check the wallet history before retrying. Retain the record
when switching preview URLs. A different deployment wallet selects a different
set of addresses.

### Review and reproduce

The bundled [mainnet inputs](src/foundation/release.json) and
[testnet inputs](src/foundation/testnets.json) pin the controller
addresses, existing KYC deployments, Safe, legacy factories, fee policy and
compiled artifacts. The operator address, network, package hash and contract
name determine each salt. The four wallet transactions call Safe's
[`MultiSendCallOnly`](https://github.com/safe-global/safe-smart-account/blob/v1.4.1/contracts/libraries/MultiSendCallOnly.sol)
directly. Its ordinary calls to [`CreateCall`](https://github.com/safe-global/safe-smart-account/blob/v1.4.1/contracts/libraries/CreateCall.sol)
deploy via CREATE2. The shared helper is the onchain creator. The Labs deployment wallet
originates each transaction and holds no factory administration rights.
No wallet or Safe nonce is needed at build time.

The UI checks helper code, authority and chain state, transaction inputs,
receipts, creation events, deployed code, factory bindings and registration
state. It rebuilds and [simulates](https://docs.safe.global/reference-smart-account/transactions/simulateAndRevert)
the Safe calls before emitting plain zero-value rows. Each factory gets two
registrations, three template and fee configurations, and wrapper protection.
Safe handles the proposal nonce and signatures. Explorer publication runs
separately on the Labs machine. The protocol inventory still needs a
receipt-backed update after deployment.

From the repository root, with dependencies and submodules installed, reproduce
the release and run the local rehearsals.

```bash
FOUNDRY_PROFILE=deploy forge build src script/common/PreparedInitCodeStorage.sol script/mock/MockArchControllerOwner.sol
node scripts/foundation-package.js --check
cd deploy-ui
npm test
npm run test:foundation:fork
npm run build:foundation
```

The fork tests use pinned blocks on all four networks. The generator preserves
`release.json` because its hash contributes to every deployment salt. It
checks the original periodic store against the frozen package and rebuilds
the other images from source. Without `--check` it writes `testnets.json` and
the separate [mainnet replacement](src/foundation/periodic-mainnet.json).

## Developer console

Release acceptance uses a reviewed package and operator runbook. See
[`deployment.md`](../docs/operations/deployment.md) for the durable artifacts
and verification model.

For a browser on another machine on a trusted LAN, the Sepolia ceremony supports
`CEREMONY_HOST` to select the build machine's LAN IPv4 address for both the UI
and Anvil RPC. Follow the [ceremony checklist](../script/deploy/CEREMONY_CHECKLIST.md)
for setup and transferring the browser's run-state export back to that machine.

The file loader below is for development and debugging only.

Use the pinned Node and npm versions from the
[JavaScript setup guide](../CONTRIBUTING.md#javascript-toolchain). Dependency
lifecycle scripts are disabled by default; explicit test and build commands still run.

```bash
cd deploy-ui
npm ci --ignore-scripts
npm run dev
```

Without a package, the start page previews the mainnet briefing. Choose
**Open developer console** to load files. A `?plan=` URL still opens the
developer console directly.

Sepolia and Anvil packages open the developer console directly. Its existing
Ethereum mainnet EOA restriction remains in place.

Start a pinned target-chain fork separately:

```bash
anvil --fork-url "$SEPOLIA_RPC_URL" --host 127.0.0.1 --port 8545
# or, for Safe rehearsal:
anvil --fork-url "$MAINNET_RPC_URL" --host 127.0.0.1 --port 8545
```

Add `http://127.0.0.1:8545` as chain `31337` in the browser wallet.

The headless acceptance tests use the mini-plan development key. They deploy a
fresh canonical Safe 1.4.1 proxy on each fork:

```bash
npm test
npm run test:fork
```

### Developer release package and modes

The packaged developer console embeds one `ceremony-<release>-<mode>.json` file. It contains:

- The exact plan bytes.
- Every Safe manifest, when using Safe mode.
- Expected addresses.

The browser recomputes every artifact hash and the package digest. It locks the
execution mode and displays a short call-time fingerprint. Embedded builds have
no file picker or mode switch.

EOA mode:

- Sends one plan transaction at a time.
- Stores progress against the exact plan-file hash.
- Re-verifies completed predicates on resume.
- Halts on any failure.

The first Sepolia deployment used three separately locked authority packages
before activation. Those packages are historical. Do not resume them.

Later maintenance packages use the current helper. They must not add an
ownership or authorization phase. Plan schema 1.1 records the required `deploy`
Foundry profile and exact ABI constructor types. The browser does not infer ABI
types from JSON values.

Safe mode also loads every `bundle-N.manifest.json` and
`expected-addresses.json`.

Before wallet interaction, it rebuilds and verifies:

- Constructor and call payloads.
- CREATE2 addresses.
- CreateCall operations.
- MultiSend transactions.

Any manifest mismatch halts execution. Protocol Kit receives the rebuilt
`DELEGATECALL (1)` transaction. It never receives untrusted manifest calldata or
the Transaction Builder import row.

Every bundle pins its Safe nonce and full EIP-712 transaction hash. On supported
public chains, API Kit proposes the transaction and polls signatures. Thresholds
and confirming owners are checked against the Safe itself.

On chain `31337`, or with `VITE_SAFE_LOCAL_ONLY=true`, a 1-of-1 Safe signs
EIP-712 and calls `execTransaction` directly. Service failure may fall back only
when the onchain threshold is exactly one. A production multi-owner Safe halts.

Without `CEREMONY_PACKAGE`, local development keeps the file and URL loaders and
the mode switch. Optional build-time defaults are:

- `VITE_MAINNET_RPC_URL`
- `VITE_SEPOLIA_RPC_URL`
- `VITE_ANVIL_RPC_URL`
- `VITE_SAFE_TX_SERVICE_URL`
- `VITE_SAFE_API_KEY`

Files may also be loaded from static URLs with CORS enabled:

```text
/?plan=<url>&manifest=<url>&manifest=<url>&expectedAddresses=<url>
```

### Build the release-specific developer console

Run these examples from the `v2-protocol` root. This gives every plan and
package path one unambiguous base.

```bash
export FOUNDRY_PROFILE=deploy
export REPO_ROOT="$(pwd -P)"

# EOA / Sepolia
export PLAN="$REPO_ROOT/deployments/sepolia/plan-v2-5.json"
export PACKAGE="$REPO_ROOT/deployments/sepolia/ceremony-v2-5-eoa.json"
node scripts/plan.js ceremony-package --plan "$PLAN" --mode eoa --out "$PACKAGE"
(cd deploy-ui && CEREMONY_PACKAGE="$PACKAGE" npm run build)

# Safe / mainnet, after bundle-simulate has rewritten the manifests
export PLAN="$REPO_ROOT/deployments/mainnet/plan-v2-5.json"
export PACKAGE="$REPO_ROOT/deployments/mainnet/ceremony-v2-5-safe.json"
node scripts/plan.js ceremony-package \
  --plan "$PLAN" \
  --mode safe \
  --bundles "$REPO_ROOT/deployments/mainnet/bundles-v2-5" \
  --out "$PACKAGE"
(cd deploy-ui && CEREMONY_PACKAGE="$PACKAGE" npm run build)
```

Serve or upload `deploy-ui/dist/` as ordinary static files. Relative asset URLs
allow hosting at any path.

Before execution:

- Publish the full ceremony digest and short fingerprint through an independent
  review channel.
- Confirm the UI shows the same values.

After every predicate is green, export `run-state-<release>.json` unchanged. The
UI names the next staging command for the three Anvil authority packages and
activation. A normal release activation passes its run-state to step 08:

```bash
export RUN_STATE=/path/to/run-state-v2-5.json
bash script/deploy/v2-5/08-finalize-inventory.sh
```
