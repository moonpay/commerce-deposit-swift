# MoonPay Commerce Deposit SDK for iOS

Let your customers deposit crypto into your app. The SDK is **headless**: it handles loading, addresses,
wallets, exchange withdrawals and deposit tracking, and you build every screen in SwiftUI or UIKit.

There are three ways to deposit:

| Method | What the customer does | Entry point |
| -- | -- | -- |
| [**Transfer Manually**](#transfer-manually) | Sends funds from any wallet or exchange to an address you show. | `customer.depositByTransfer(currency:)` |
| [**Connect Wallet**](#connect-wallet) | Picks a wallet app (Phantom, Solflare, MetaMask, Trust Wallet, Rabby, OKX Wallet) and approves the deposit there. | `customer.wallets(for:)` → `customer.deposit(currency:amount:from:)` |
| [**Connect Exchange**](#connect-exchange-coinbase) | Signs in to Coinbase, picks an account, network and amount, and confirms with their Coinbase 2FA code. | `customer.connectExchange(.coinbase)` |

All three run on a **Deposit Customer** that you load once from a token your backend issues.

**Contents:** [Install](#install) · [Concepts](#concepts) · [Quick start](#quick-start) ·
[Transfer Manually](#transfer-manually) · [Connect Wallet](#connect-wallet) ·
[Connect Exchange](#connect-exchange-coinbase) · [Errors](#errors) · [API reference](#api-reference) ·
[Integration checklist](#integration-checklist) · [Testing](#testing)

## Install

You need iOS 17 or later and Xcode 27.2 or later. The package ships as a prebuilt binary (XCFramework), so
there's no source to compile.

**Xcode:** File → Add Package Dependencies, enter the URL below, pick a version, then add the
`MoonPayCommerceDeposit` library to your app target.

```text
https://github.com/moonpay/commerce-deposit-swift
```

**Package.swift:**

```swift
dependencies: [
    .package(url: "https://github.com/moonpay/commerce-deposit-swift", exact: "<version>")
],
targets: [
    .target(
        name: "MyApp",
        dependencies: [.product(name: "MoonPayCommerceDeposit", package: "commerce-deposit-swift")]
    )
]
```

Versions are listed on the repo's [Releases](https://github.com/moonpay/commerce-deposit-swift/releases) page.
While the SDK is in beta (`1.0.0-beta.N`), pin an exact version: a beta can change the API.

```swift
import MoonPayCommerceDeposit
```

## Concepts

- **Deposit**: your setup in the MoonPay Commerce dashboard: which currencies you accept and where the funds go.
  You usually have one per integration.
- **Deposit Customer** (`DepositCustomer`): one of your users. Your backend creates it and gets a **token**, and the
  app loads the customer from that token. It lists the currencies (`currencies`), networks (`blockchains`) and
  methods (`methods`) available to that user.
- **Deposit task** (`DepositTask`): one deposit, from start to finish. You create it from the customer, call
  `run()` and render its `status`. Transfer Manually and Connect Wallet give you one directly; Connect Exchange
  gives you one once Coinbase has sent the funds.
- **Amounts** (`MinimalUnitAmount`): integer strings in the currency's smallest unit, plus `decimals`. Make one with
  `MinimalUnitAmount(decimal: "1.5", decimals: currency.decimals)` and display one with `amount.decimalString`.
  These conversions never go through `Double`.
- **Networks** (`BlockchainSymbol`, `BlockchainConfigBlockchain`): `currency.blockchain` is a symbol, and
  `customer.blockchain(symbol)` gives the full entry with `displayName`, `iconURL` and `explorerURL(txHash:)`.

```mermaid
flowchart LR
    B[Your backend] -- "POST /deposit-customers → token" --> A[Your app]
    A -- "DepositSession(token:).load()" --> C[DepositCustomer]
    C -- "depositByTransfer(currency:)" --> T[DepositTask]
    C -- "deposit(currency:amount:from:)" --> T
    C -- "connectExchange(.coinbase)" --> E[ExchangeDeposit] -- ".depositing(task)" --> T
    T -- "status → .completed" --> A
    MC[MoonPay Commerce] -- "webhook" --> B
```

## Quick start

### 1. Get a Deposit Customer token (your backend)

First create a **Deposit** in the MoonPay Commerce dashboard. Then create a **Deposit Customer** from your backend
for each of your users. The Public API Key identifies your account and the Secret API Key authenticates the call.
**Never make this call from the app**, because that would expose the secret key.

```http
POST https://api.hel.io/v1/deposit-customers/api-key?apiKey=<Public API Key>
Authorization: Bearer <Secret API Key>
Content-Type: application/json

{
  "depositId": "<your Deposit id>",
  "customerId": "<your id for this user>",
  "recipientPublicKeys": ["<wallet that receives the funds>"]
}
```

Send the `token` from the response to your app.
[How to get API keys](https://dev.commerce.moonpay.com/reference/getting-started) ·
[API reference](https://dev.commerce.moonpay.com/reference/deposit-customers/create)

### 2. Load the Deposit Customer and show a deposit (your app)

This is a complete Transfer Manually flow. The customer picks a currency, then sees the address and a QR code
until the deposit arrives.

```swift
import CoreImage.CIFilterBuiltins
import MoonPayCommerceDeposit
import SwiftUI

struct DepositView: View {
    @State private var session: DepositSession

    init(token: String) {  // the Deposit Customer token from your backend
        _session = State(initialValue: DepositSession(token: token))
    }

    var body: some View {
        NavigationStack {
            switch session.phase {
            case .idle, .loading:
                ProgressView()
            case .ready(let customer):
                List(customer.currencies) { currency in
                    let network = customer.blockchain(currency.blockchain)?.displayName ?? currency.blockchain.rawValue
                    NavigationLink("\(currency.symbol) on \(network)") {
                        TransferView(customer: customer, currency: currency)
                    }
                }
                .navigationTitle("Deposit")
            case .failed(let error):
                Text(error.localizedDescription)
                Button("Try again") { Task { await session.load() } }
            }
        }
        .task { await session.load() }
    }
}

struct TransferView: View {
    @StateObject private var task: DepositTask

    init(customer: DepositCustomer, currency: Currency) {
        _task = StateObject(wrappedValue: customer.depositByTransfer(currency: currency))
    }

    var body: some View {
        VStack(spacing: 16) {
            switch task.status {
            case .awaitingFunds(let destination):
                Text("Send \(destination.currency.symbol) on \(destination.blockchain.displayName) to")
                QRCodeView(text: destination.qrPayload)
                Text(destination.address)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
            case .sweeping:  // funds arrived; MoonPay Commerce is processing them
                ProgressView("Processing your deposit…")
            case .completed:
                Label("Deposit received", systemImage: "checkmark.circle")
            case .failed(let error):
                Text(error.localizedDescription)
            default:
                ProgressView()
            }
        }
        .padding()
        .task { await task.run() }                              // starts the deposit, stops with the screen
        .navigationBarBackButtonHidden(task.status.isBusy)      // funds are moving: keep the screen
    }
}

struct QRCodeView: View {
    let text: String

    var body: some View {
        if let image = qrImage() {
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .frame(width: 200, height: 200)
        }
    }

    private func qrImage() -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}
```

How loading works:

- `DepositSession` is `@Observable` and runs on the main actor. It loads the Deposit Customer once, and SwiftUI
  redraws as `phase` changes.
- `load()` never throws. A failure becomes `.failed(error)`, and calling `load()` again retries. Network errors are
  retried for you first. A call made while a load is running waits for that load instead of starting another.
- `refresh()` reloads and keeps the current data on screen. While it runs, `isRefreshing` is true. If it fails, the
  error goes to `refreshError`.
- A session belongs to one token. For a different token, create a new session.
- Outside SwiftUI you can load directly: `let customer = try await DepositClient().depositCustomer(token: token)`.
  It throws only `DepositError`.

### 3. Credit the customer (your backend)

You can show success in the app when the status is `.completed`, but only credit the customer from
[webhooks](https://dev.commerce.moonpay.com/docs/deposits) on your backend. The app's status is for the UI only.

### Picking which methods to offer

`customer.methods` says which methods this Deposit Customer has and whether each one is enabled:

```swift
func isEnabled(_ id: DepositFlowMethodId) -> Bool {
    customer.methods.contains { $0.id == id && $0.enabled }
}
// isEnabled(.transfer), isEnabled(.connectWallet), isEnabled(.connectExchange)
```

Each method has an `order`, an optional `title` and `badge`, and a `disabledReason`. `DepositFlowMethodId` also has
`.card` and `.bank`, which this SDK doesn't run yet, so don't offer them. Unknown values decode to `.unknown(raw)`.

A method that isn't `enabled` says why in `disabledReason`, so you can hide it or show it greyed out:

| `disabledReason` | Meaning |
| -- | -- |
| `.merchantDisabled` | You turned the method off in the MoonPay Commerce dashboard. |
| `.notConfigured` | The method is on, but your account is missing something it needs. Contact MoonPay Commerce. |
| `.notSupportedByClient` | Available on web, but not yet in the native SDKs. |
| `.unknown(raw)` | A newer reason this SDK version doesn't know. Treat it as unavailable. |

---

## Transfer Manually

The customer sends funds from any wallet or exchange to an address you show. The SDK watches until MoonPay
Commerce has received and processed the deposit. [Quick start](#2-load-the-deposit-customer-and-show-a-deposit-your-app)
has a complete screen.

### Start a deposit

```swift
let task = customer.depositByTransfer(currency: currency)
```

Keep the task in your view as a `@StateObject` and start it with `.task { await task.run() }`. `DepositTask` is an
`ObservableObject`, so your view redraws whenever `task.status` changes.

### Statuses

- `.idle`, `.preparing`: the SDK is getting the address. Show a loader.
- `.awaitingFunds(destination)`: show `destination.address` and a QR code of `destination.qrPayload`. Also show
  `destination.currency.symbol` and `destination.blockchain.displayName` so the customer sends the right currency
  on the right network.
- `.sweeping(isRetrying:)`: the funds arrived and MoonPay Commerce is processing them. Show progress and don't let
  the customer leave the screen. `isRetrying` means processing hit a temporary error and is trying again.
- `.completed(receipt)`: success.
- `.failed(error)`: see [Errors](#errors). For example, funds below the minimum end with `.failed`, with
  `error.kind == .sweepLowBalance`.
- `.cancelled`: you called `task.cancel()`, for example from a "Close" button.

`task.status.isBusy` is true while funds are moving (`.sweeping`, and `.submitting` for wallet and exchange
deposits). While it's true, hide the back button or block dismissing the screen.

Always include a `default` case when you switch on a status, because future versions may add new ones.

### Minimum amount

Deposits below the minimum aren't processed. Show the minimum next to the address:

```swift
if let minimum = customer.minimumDepositUSD(on: currency.blockchain)?.decimalString {
    Text("Minimum deposit: $\(minimum)")
}
```

### Partial deposits

After a partial deposit, the status goes back to `.awaitingFunds` with `destination.remainingDue` set to the amount
still missing (`remainingDue.decimalString`). Show it, and keep the address on screen.

### Open in a wallet (EVM)

On EVM chains the SDK can open MetaMask or Trust Wallet with the transfer already filled in: amount, token,
network and address. Rabby and OKX Wallet have no such link, so the SDK opens MoonPay Commerce's deposit page in
the wallet's browser instead, on the currency's network with the currency selected. The customer approves connecting,
enters the amount (the page doesn't fill it in yet) and approves the transfer. These two need
`DepositEnvironment.hostedPageURL` (set for `.production`), your Connect Wallet method turned on, and no direct
recipients.

```swift
let wallets = customer.transferLinkWallets(for: currency)  // e.g. [.metaMask, .trust, .rabby, .okx]; empty on non-EVM chains
// When the customer taps one, start this task the same way as above:
let task = customer.depositByTransfer(currency: currency, amount: amount, openingIn: wallet)
```

- `amount` is a `MinimalUnitAmount` in the currency's decimals.
- Each wallet is offered only on the networks it supports (Ethereum, Base, BNB, Polygon, Arbitrum, …). If the
  customer hasn't enabled a network in MetaMask, MetaMask shows a "network not found" error. They can still send
  manually.
- MetaMask can't read very large amounts of a chain's own coin (ETH, POL, …). At 1,000 or more (10^21 minimal units)
  the task fails with `.invalidAmount`. Tokens have no such limit.
- The wallet opens when the task runs. MetaMask first shows its own warning about opening a link. The customer
  confirms in the wallet and then switches back to your app, because no wallet returns on its own. Tell them how
  before the wallet opens, for example: "After confirming, tap ◀ YourApp at the top left to come back". The deposit
  keeps waiting meanwhile, and funds are processed even if the customer comes back late.
- The statuses are the same as above. Keep the address on screen during `.awaitingFunds` in case the customer sends
  another way. The customer can change the amount in the wallet, and whatever arrives is deposited.
- If the task ends `.failed` with `.walletNotInstalled`, the wallet isn't on the device. Offer the plain transfer.

### Closing the screen

- Leaving the screen stops the deposit, because the task is released with the view. To stop it from a button, call
  `task.cancel()`.
- Funds sent just before the customer leaves are still processed. Credit them from your backend webhooks.
- Once the status is `.sweeping`, the funds are already moving and the deposit can't be stopped.

---

## Connect Wallet

The customer picks a wallet app and the deposit runs in it. The SDK lists the wallets that can deposit a currency
and runs each wallet's flow. A wallet added in a later SDK version shows up in your app without code changes.

Show Connect Wallet only when the method is enabled (`isEnabled(.connectWallet)`, see
[Picking which methods to offer](#picking-which-methods-to-offer)). `customer.wallets(for:)` checks it for Rabby and
OKX Wallet only, so it can still list Phantom, Solflare, MetaMask and Trust Wallet when the method is off.

### Quick start

```swift
// Once, at launch (see Setup below)
MoonPayCommerceDepositSDK.configure(appURL: URL(string: "https://example.com")!, urlScheme: "myapp")

// One button per wallet, only when your Connect Wallet method is enabled
ForEach(customer.wallets(for: currency)) { wallet in
    Button(wallet.name) { task = customer.deposit(currency: currency, amount: amount, from: wallet) }
}
```

Run the task like any other (`.task { await task.run() }`) and show its `status`. `wallet.id` is a stable key
(`phantom`, `solflare`, `metamask`, `trust`, `rabby`, `okx`) you can use for your own icons. `customer.wallets(for:)` is empty when
no wallet can deposit the currency. In that case, offer Transfer Manually.

| Wallet | Chains | What the customer does |
| -- | -- | -- |
| Phantom, Solflare | Solana | Approves connecting, then approves the transfer, returning to your app each time. |
| MetaMask, Trust Wallet | EVM networks the wallet supports | Confirms the prefilled transfer, then switches back to your app. See [Open in a wallet](#open-in-a-wallet-evm). |
| Rabby, OKX Wallet | EVM networks the deposit page supports (for OKX, its main ones: Ethereum, Polygon, Base, Arbitrum, BNB, Avalanche, Optimism) | Opens MoonPay Commerce's deposit page in the wallet's browser with the currency selected; approves connecting, enters the amount, approves the transfer, then switches back to your app. The receipt names the currency you started the deposit with. Not offered when your Connect Wallet method is off or you receive wallet deposits directly. |

Statuses:

- Phantom, Solflare: `.preparing` → `.awaitingSignature` (connecting) → `.preparing` (MoonPay Commerce prepares the
  transfer; nothing is open in the wallet) → `.awaitingSignature` (approving) → `.submitting` → `.sweeping` (may be
  skipped) → `.completed`. `.cancelled` means the customer declined, or came back without answering, so nothing was
  sent. On a chain where you receive deposits directly, the transfer goes to your own address: the deposit completes
  once MoonPay Commerce has submitted it, and it may still fail to land. MoonPay Commerce doesn't watch your address,
  so no deposit webhook comes for these: check they arrived in your own wallet.
- MetaMask, Trust Wallet, Rabby, OKX Wallet: `.preparing` → `.awaitingFunds` → `.sweeping` → `.completed`, the same as Transfer
  Manually. These wallets never report back, so give the screen a Close button that calls `task.cancel()`. Funds the
  customer already sent still arrive after that.
- Any wallet can fail with `.walletNotInstalled`. Offer another wallet or Transfer Manually.

If you need the wallet's address or balances first (for example, for a "Max" button), connect it yourself with
[`connectWallet`](#connecting-yourself-address-and-balances). Connecting yourself also lets the customer make several
deposits after approving the connection once. `deposit(currency:amount:from:)` asks them to connect every time.

### Setup

Phantom and Solflare send their answers back to your app through a custom URL scheme. MetaMask, Trust Wallet, Rabby
and OKX Wallet don't need this setup.

**1. Register a URL scheme** in your app's Info.plist (in Xcode: target → Info → URL Types), for example `myapp`:

```xml
<key>CFBundleURLTypes</key>
<array>
    <dict>
        <key>CFBundleURLSchemes</key>
        <array>
            <string>myapp</string>
        </array>
    </dict>
</array>
```

**2. Configure the SDK once at launch**, before any wallet deposit. Without this, Phantom and Solflare deposits fail
with `.invalidConfiguration`.

```swift
MoonPayCommerceDepositSDK.configure(appURL: URL(string: "https://example.com")!, urlScheme: "myapp")
```

- `appURL` is your website and must use `https`. The wallet uses it to check the request.
- `urlScheme` is the scheme from step 1, without `://`. Replies arrive on `<urlScheme>://moonpay-deposit-wallet/…`,
  so your own links on the same scheme aren't affected.

**3. Pass incoming URLs to the SDK.** `handle(_:)` returns `false` for links that aren't wallet replies, so your own
links still work:

```swift
WindowGroup {
    ContentView()
        .onOpenURL { url in
            if !MoonPayCommerceDepositSDK.handle(url) { handleMyOwnLink(url) }
        }
}
```

UIKit with scenes: call `MoonPayCommerceDepositSDK.handle(url)` for each URL in `scene(_:openURLContexts:)`. Also
call it in `scene(_:willConnectTo:options:)` for `connectionOptions.urlContexts`, which covers a cold launch from the
link. UIKit without scenes: use `application(_:open:options:)` and `launchOptions[.url]`.

### Hide wallets that aren't installed

`wallet.installation` is `.installed`, `.notInstalled` or `.unknown`. iOS only answers for schemes your Info.plist
lists under `LSApplicationQueriesSchemes`. Add each wallet's `walletScheme` there: `phantom`, `solflare`, `metamask`,
`trust`, `rabby` and `okx`, not your own scheme.

```xml
<key>LSApplicationQueriesSchemes</key>
<array>
    <string>phantom</string>
    <string>solflare</string>
    <string>metamask</string>
    <string>trust</string>
    <string>rabby</string>
    <string>okx</string>
</array>
```

- Without these entries every wallet is `.unknown`. Show those wallets anyway. Wallets added in later SDK versions
  also stay `.unknown` until you list their scheme.
- `.installed` is a strong hint, not a guarantee. A deposit can still fail with `.walletNotInstalled`, for example
  when the customer has turned off the wallet's links.
- `installation` isn't observed. Read it again when your app becomes active, in case the customer installed the
  wallet meanwhile.
- Deposits themselves don't need `LSApplicationQueriesSchemes`. Only `installation` does.

### Connecting yourself: address and balances

For a "Max" button, or to show the connected address, connect the wallet first and then deposit from it. Phantom and
Solflare are available as providers:

```swift
import MoonPayCommerceDeposit
import SwiftUI

struct WalletDepositView: View {
    let customer: DepositCustomer  // the loaded Deposit Customer

    @State private var wallet: ConnectedWallet?
    @State private var task: DepositTask?
    @State private var amountText = ""
    @State private var errorMessage: String?

    var body: some View {
        Form {
            if let task {
                WalletDepositStatusView(task: task)
            } else if let wallet, let currency = wallet.currencies.first {
                TextField("Amount in \(currency.symbol)", text: $amountText)
                    .keyboardType(.decimalPad)
                Button("Deposit") {
                    let text = amountText.replacingOccurrences(of: ",", with: ".")
                    if let amount = MinimalUnitAmount(decimal: text, decimals: currency.decimals) {
                        task = wallet.deposit(currency: currency, amount: amount)
                    } else {
                        errorMessage = "Enter a valid amount."
                    }
                }
            } else {
                Button("Connect Phantom") { Task { await connect() } }
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }
        }
    }

    private func connect() async {
        do {
            wallet = try await customer.connectWallet(
                .phantom(appURL: URL(string: "https://example.com")!, urlScheme: "myapp")  // or .solflare(…)
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct WalletDepositStatusView: View {
    @ObservedObject var task: DepositTask

    var body: some View {
        Group {
            switch task.status {
            case .awaitingSignature:
                Text("Approve the deposit in Phantom")
            case .submitting, .sweeping:
                ProgressView("Sending your deposit…")
            case .completed:
                Label("Deposit received", systemImage: "checkmark.circle")
            case .failed(let error):
                Text(error.localizedDescription)
            case .cancelled:
                Text("Deposit cancelled")
            default:
                ProgressView()
            }
        }
        .task { await task.run() }
        .interactiveDismissDisabled(task.status.isBusy)
    }
}
```

- `connectWallet` and `run()` open the wallet themselves. If the customer comes back without answering, they end
  with `.cancelled` a few seconds later.
- `connectWallet` takes its own `appURL` and `urlScheme`, with the same rules as `configure`. You still need the URL
  type and the `handle(_:)` call from Setup.
- `wallet.address` is the connected address and `wallet.currencies` are the Deposit Customer's currencies on the
  wallet's network (Solana).
- The connection lasts until the app closes. Connect again after a relaunch.

#### Statuses

- `.preparing`: building the transfer.
- `.awaitingSignature`: the wallet is open for the customer to approve. Nothing has been sent.
- `.submitting`: the customer approved and the transfer is being sent.
- `.sweeping`: the funds arrived and MoonPay Commerce is processing them. This step can be too quick to see.
- `.completed`, `.failed(error)`, and `.cancelled` (the customer declined in the wallet, or you called
  `task.cancel()` before they approved).

#### Amount and Max

- `wallet.currencies`: what this wallet can deposit.
- `try await wallet.balances()`: for each currency, `balance` and `maxDepositable`. `maxDepositable` is the balance
  minus what the wallet needs for the network fee, so use it for a "Max" button.
- Amounts are `MinimalUnitAmount`. `MinimalUnitAmount(decimal:decimals:)` returns `nil` for invalid input or for more
  decimals than the currency has. It only accepts `.` as the decimal separator, so convert `"1,5"` first. Display
  amounts with `amount.decimalString`.

### After the customer approves

Once the status reaches `.submitting`, the funds may already be on their way:

- Keep the progress on screen. The deposit can't be cancelled at this point, and `task.status.isBusy` is true.
- If the deposit then fails, check `error.fundsMayHaveMoved`. When it's true, don't suggest depositing again. Ask the
  customer to check their wallet's activity and point them to support. After approval, only `.transferExpired` and
  `.transferRejected` mean nothing left the wallet.
- The SDK keeps nothing on disk. If the app is killed after approval, the SDK can't pick the deposit up again. Ask
  the customer to check their wallet before depositing again.
- A completed receipt carries the transaction signature (`receipt.transactionSignature`). For an explorer link, use
  `explorerURL(txHash:)` on the wallet's network: `customer.blockchain(wallet.blockchain)?.explorerURL(txHash: signature)`.

### App Store export compliance

The SDK encrypts its messages to Phantom and Solflare with the public-domain library
[TweetNaCl](https://tweetnacl.cr.yp.to). Mention this when you answer App Store Connect's encryption questions.

---

## Connect Exchange (Coinbase)

The customer connects their Coinbase account, picks what to send and on which network, and confirms with their
Coinbase 2FA code. The funds go to their deposit wallet and are processed like any other deposit.

`ExchangeDeposit` holds the whole flow, and you draw each step with your own views. The SDK works out every rule:
the default network, Max, validation, 2FA attempts, expiry, and what to offer after a failure. Your views only read
`state` and call actions.

- `ExchangeDeposit` is `@Observable` and runs on the main actor. Create one per screen and keep it, for example in
  `@State`.
- Async actions never throw. A failure becomes `.failed`.
- An action called in a state it doesn't apply to does nothing, so a double tap sends only one request.

First check that the Deposit Customer has Connect Exchange enabled. Without it, `connect()` fails with
`.invalidConfiguration`.

```swift
customer.methods.contains { $0.id == .connectExchange && $0.enabled }
```

### Setup

There's nothing to set up. The customer signs in on Coinbase's site in a sheet the SDK opens over your app
(`ASWebAuthenticationSession`, which shares Safari's cookies, saved passwords and passkeys). The SDK closes the sheet
once sign-in completes, so you need no URL scheme, no `onOpenURL` and no associated domains. iOS shows its
"wants to use coinbase.com to sign in" alert first.

To choose the window the sheet appears over, pass
`customer.connectExchange(.coinbase, presentationAnchor: { myWindow })`. By default the system uses the key window.

### Example

```swift
import MoonPayCommerceDeposit
import SwiftUI

struct CoinbaseDepositView: View {
    @State private var exchange: ExchangeDeposit

    init(customer: DepositCustomer) {  // the loaded Deposit Customer
        _exchange = State(initialValue: customer.connectExchange(.coinbase))
    }

    var body: some View {
        Form {
            switch exchange.state {
            case .idle:
                Button("Connect Coinbase") { Task { await exchange.connect() } }
            case .selecting(let selection):
                SelectionSection(selection: selection, exchange: exchange)
            case .verifyingTwoFactor(let challenge):
                TwoFactorSection(challenge: challenge, exchange: exchange)
            case .depositing(let task):
                DepositProgress(task: task)
            case .failed(let error, let recovery):
                Text(error.localizedDescription)
                ForEach(recovery, id: \.self) { option in
                    Button(title(option)) { Task { await exchange.recover(option) } }
                }
            default:  // .authenticating, .loadingAccounts, .withdrawing, and future states
                ProgressView()
            }
        }
        .toolbar {
            Button("Disconnect") { exchange.disconnect() }
        }
    }

    private func title(_ option: ExchangeRecovery) -> String {
        switch option {
        case .reconnect: "Reconnect"
        case .retry: "Try again"
        case .startOver: "Start over"
        case .chooseAnotherNetwork: "Choose another network"
        case .useMax: "Use the maximum"
        @unknown default: "Continue"
        }
    }
}

struct SelectionSection: View {
    let selection: ExchangeSelection
    let exchange: ExchangeDeposit

    var body: some View {
        if selection.customerDisabledReason != nil {
            Text("Deposits aren't available for this account.")
        }
        ForEach(selection.accounts) { account in
            Button {
                exchange.selectAccount(id: account.id)
            } label: {
                LabeledContent(account.name, value: "\(account.balance) \(account.currency)")
            }
            .disabled(!selection.isSelectable(account))
        }
        if selection.supportedBlockchains.count > 1, let current = selection.selectedBlockchain {
            Picker("Network", selection: Binding(get: { current }, set: { exchange.selectBlockchain($0) })) {
                ForEach(selection.supportedBlockchains) { Text($0.displayName).tag($0.symbol) }
            }
        }
        if selection.selectedAccount != nil {
            TextField("Amount", text: Binding(get: { selection.amount }, set: { exchange.setAmount($0) }))
                .keyboardType(.decimalPad)
            Button("Max") { exchange.useMax() }
            if let message = selection.validation?.message { Text(message).foregroundStyle(.red) }
            Button("Withdraw") { Task { await exchange.withdraw() } }
                .disabled(!selection.canWithdraw)
        }
    }
}

struct TwoFactorSection: View {
    let challenge: ExchangeTwoFactorChallenge
    let exchange: ExchangeDeposit
    @State private var code = ""

    var body: some View {
        Picker("Code from", selection: Binding(get: { challenge.codeType }, set: { exchange.selectTwoFactorCodeType($0) })) {
            Text("SMS").tag(TwoFactorCodeType.sms)
            Text("Authenticator app").tag(TwoFactorCodeType.totp)
        }
        TextField("\(challenge.codeLength)-digit code", text: $code)
            .textContentType(.oneTimeCode)
            .keyboardType(.numberPad)
            .onChange(of: code) { code = challenge.sanitizedCode(code) }
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if let seconds = challenge.expiryRemainingSecs(at: context.date) { Text("Expires in \(seconds) s") }
            Button("Resend") { Task { await exchange.resendTwoFactor() } }
                .disabled(!challenge.canResend(at: context.date))
            if challenge.isExpired(at: context.date) {
                Button("Start over") { exchange.startOver() }
            } else {
                Button("Submit") { Task { await exchange.submitTwoFactor(code: code) } }
                    .disabled(!challenge.canSubmit(code: code, at: context.date))
            }
        }
        if challenge.showsAttemptsWarning { Text("\(challenge.attemptsRemaining) attempts left") }
        if let error = challenge.lastError { Text(error.localizedDescription).foregroundStyle(.red) }
    }
}

struct DepositProgress: View {
    @ObservedObject var task: DepositTask

    var body: some View {
        switch task.status {
        case .completed: Label("Deposit received", systemImage: "checkmark.circle")
        case .failed(let error): Text(error.localizedDescription)
        default: ProgressView("Your deposit is on its way…")
        }
    }
}
```

### States

```mermaid
stateDiagram-v2
    [*] --> idle
    idle --> authenticating: connect()
    authenticating --> loadingAccounts
    authenticating --> idle: sheet closed
    loadingAccounts --> selecting
    selecting --> withdrawing: withdraw()
    withdrawing --> verifyingTwoFactor: 2FA required
    withdrawing --> depositing: no 2FA
    verifyingTwoFactor --> depositing: submitTwoFactor(code:)
    depositing --> [*]: task completes or fails
    authenticating --> failed
    loadingAccounts --> failed
    withdrawing --> failed
    verifyingTwoFactor --> failed
    failed --> authenticating: recover(.reconnect)
    failed --> selecting: recover(.startOver / .chooseAnotherNetwork / .useMax)
```

- `.idle`: offer "Connect Coinbase".
- `.authenticating`: the Coinbase sheet is open, or the SDK is checking a saved connection. Closing the sheet goes
  back to `.idle`. With `signIn: .external`, sign-in happens in the Coinbase app or Safari, so offer a Cancel button
  that calls `disconnect()`.
- `.loadingAccounts`: the SDK is listing the customer's Coinbase accounts.
- `.selecting(selection)`: the customer chooses the account, network and amount.
- `.withdrawing`: the SDK is asking Coinbase to send. An account without 2FA sends during this step.
- `.verifyingTwoFactor(challenge)`: Coinbase wants a 2FA code, and nothing has left Coinbase yet. A wrong code keeps
  this state with one fewer attempt. Once the code expires (`challenge.isExpired(at:)`), offer "Start over". If the
  connection drops while a code is being checked, the state stays here with `challenge.outcomeUnknown` set, and the
  code can be sent again even after it expires, because Coinbase may already have accepted it.
- `.depositing(task)`: Coinbase sent the funds. The task's status goes `.submitting` → `.sweeping` → `.completed`.
  It can't be cancelled, and the SDK runs it itself, so you only need to observe it. Once the task has finished,
  `startOver()` lists the accounts again (with fresh balances) for another deposit.
- `.failed(error, recovery)`: show the error and one button per recovery option.

Always include a `default` case when you switch on the state, because future versions may add new ones.

### Choosing account, network and amount

- `selection.accounts` lists the accounts that can be deposited from first. Show the others disabled
  (`selection.isSelectable(account)` is false), together with their `disabledReason`. When every account says
  `.depositCustomerDisabled`, `selection.customerDisabledReason` is set. Show that message once, above the list.
  The SDK has no copy for these, so write your own, for example:

  | `disabledReason` | Meaning | Example copy |
  | -- | -- | -- |
  | `.depositCustomerDisabled` | Deposits are off for this Deposit Customer, so every account says this. | "Deposits aren't available right now." |
  | `.noRoute` | Coinbase can't send this asset on any network the deposit accepts. | "This asset can't be deposited." |
  | `.withdrawalsDisabled` | Coinbase doesn't allow withdrawals from this account. | "Coinbase doesn't allow withdrawals from this account." |
  | `.belowMinimum` | The whole balance is worth less than the deposit minimum on the account's default network. | "Balance is below the minimum deposit." |
  | `.unknown(raw)` | A newer reason this SDK version doesn't know. | "Not available for deposits." |

- `account.isDepositable` is false only when MoonPay Commerce said the account can't be deposited from (`quotable ==
  false`). Unknown counts as depositable, and the backend still checks when the customer withdraws.
- `account.balanceUsd` is the balance in USD when it's known. The SDK doesn't convert currencies itself, so when it's
  missing, show only the crypto amount.
- The network starts as the account's default. When `selection.supportedBlockchains` has more than one entry, show a
  picker. Picking another account resets the network.
- `selection.max` is the most Coinbase can send after its network fee (the plain balance when Coinbase didn't say).
  `exchange.useMax()` fills it in.
- `selection.validation` explains why the amount can't be withdrawn yet: `.empty`, `.invalid`, `.aboveMax` or
  `.belowMinimum`. `.belowMinimum` comes from Coinbase for the chosen network. `validation.message` is ready-to-show
  English copy. `selection.canWithdraw` tells you when to enable the Withdraw button.
- Amounts are decimal text with `.` as the separator. Convert the locale's separator first (`"1,5"` in German).

### Two-factor code

- `challenge.codeType` is `.sms` (7 digits) or `.totp` (6 digits). It starts as `.sms`, so offer a switch for
  authenticator-app users: `selectTwoFactorCodeType(_:)`. `challenge.codeLength` follows the type.
- `challenge.sanitizedCode(_:)` keeps only digits, up to the code length.
- `canSubmit(code:at:)`, `canResend(at:)`, `isExpired(at:)` and `expiryRemainingSecs(at:)` take the current time, so
  drive them from a `TimelineView`.
- `challenge.resendAvailableAt` is when "Resend" unlocks, for a "Resend in 30 s" countdown. Enable the button with
  `canResend(at:)`, which also checks the code type (resending is only for SMS), expiry and a resend in flight.
- `showsAttemptsWarning` and `attemptsRemaining` show how many tries are left. `lastError` is the last wrong-code
  error.

### Recovery

| Option | What it does |
| -- | -- |
| `.reconnect` | Opens the Coinbase sign-in again. The account, network and amount come back if they still apply. |
| `.retry` | Runs the step that failed again. |
| `.startOver` | Goes back to choosing, with the same accounts. |
| `.chooseAnotherNetwork` | Goes back to choosing, to pick another network. |
| `.useMax` | Goes back to choosing, with the amount set to the most Coinbase said it can send. |

### Saved connections and disconnecting

The SDK keeps the Coinbase connection in the Keychain, per Deposit Customer, so a returning customer skips sign-in
while the connection is still valid (about 10 minutes after sign-in). `disconnect()` forgets the connection. It does nothing while Coinbase may be
sending (a withdrawal, code check or resend in flight, or a deposit under way), so the money can always be followed.

### After the code is accepted

The money has left Coinbase, so keep the progress on screen until the task ends. The SDK also moves to this state
when Coinbase may have sent without confirming it (it failed on its side mid-confirm, or a resend went through
without a code). In that case the task follows the deposit wallet and has no `transactionSignature`. If the task
fails, `error.fundsMayHaveMoved` is true, so don't suggest depositing again. Ask the customer to check their Coinbase
activity and point them to support.

### Signing in outside your app

> **Preview.** The default sheet is the recommended option. Whether the Coinbase app claims Coinbase's sign-in link
> hasn't been confirmed on a device yet.

To sign in in the Coinbase app when it's installed, or in Safari otherwise, pass `signIn: .external`:

```swift
let exchange = customer.connectExchange(.coinbase, signIn: .external)
```

iOS opens the sign-in link the same way a tapped link opens: in the Coinbase app if it claims the link, otherwise in
Safari, with the customer's saved passwords and passkeys either way. You still need no URL scheme or link handling.
How it differs from the sheet:

- The customer comes back to your app themselves, using the ◀ link iOS shows at the top left. The connection
  completes as soon as they're back. The SDK also checks every 2 seconds while your app is running.
- They need to be back within about 10 minutes of tapping Connect. After that, Coinbase's sign-in expires and the
  connection fails with `.reconnect`. If iOS closes your app meanwhile, they need to connect again.
- The SDK can't tell when the customer gives up, so `.authenticating` lasts until they sign in, it times out (about 3
  minutes of your app running; time suspended in the background doesn't count), or you call `disconnect()`. Offer a
  Cancel button during `.authenticating` that calls `disconnect()`.
- The SDK can't close Safari or the Coinbase app, so Coinbase's "you can close this" page stays open there.

---

## Errors

Everything the SDK throws or reports is a `DepositError`:

- `error.localizedDescription`: an English message you can show the customer as is. For Connect Exchange, it's the
  backend's explanation when one is available.
- `error.isRetryable`: whether to offer "Try again". To retry a deposit, start a new task, because a finished task
  keeps its result.
- `error.fundsMayHaveMoved`: true when funds may already have left the customer's wallet or exchange. When it's true,
  never offer a new deposit, because the customer could pay twice. Ask them to check their wallet or exchange activity,
  and point them to support.
- `error.kind`: what happened, for when you want your own message or flow.

### Loading the Deposit Customer

| `kind` | Meaning | Try again |
| -- | -- | -- |
| `.customerDisabled` | Deposits are turned off for this customer. Don't offer deposits. | No |
| `.flowUnavailable` | Deposits aren't available right now. | Yes |
| `.noDepositOptions` | Nothing can be deposited right now. | Yes |
| `.invalidToken` | The Deposit Customer token is malformed. Check what your backend sends. | No |
| `.notFound` | MoonPay Commerce doesn't know this token. Check what your backend sends. | No |

### Transfer Manually

| `kind` | Meaning | Try again |
| -- | -- | -- |
| `.chainUnsupported` | Deposits on this network aren't available right now. | Yes |
| `.sweepLowBalance` | The amount received is below the minimum deposit. | No |
| `.sweepFailed` | The deposit couldn't be processed. Point the customer to support. | No |
| `.sweepTimedOut` | Processing is taking longer than expected. Point the customer to support. | No |
| `.walletNotInstalled` | Open in a wallet: the wallet isn't installed. Offer the plain transfer. | No |
| `.invalidAmount` | Open in a wallet: the amount isn't valid for this currency or wallet. | No |

A failure after the address was shown always has `fundsMayHaveMoved` set, because the customer may already have sent.

### Connect Wallet

Connecting:

| `kind` | Meaning | Try again |
| -- | -- | -- |
| `.walletNotInstalled` | The wallet app isn't installed, or its links are turned off. | No |
| `.walletRejected` | The customer declined in the wallet. | Yes |
| `.walletFailed` | The wallet answered with an error, for example it couldn't reach the network. | Yes |
| `.walletDisconnected` | The customer disconnected or switched accounts in the wallet. | No: offer "Connect again" |
| `.balancesUnavailable` | The wallet's balances couldn't be read. | Yes |
| `.invalidConfiguration` | Your app's setup is wrong: `configure` wasn't called, `appURL` isn't `https`, or the URL scheme isn't in Info.plist. This is a bug for you to fix, not something the customer can retry. | No |
| `.noDepositOptions` | `connectWallet(_:)`: nothing this wallet can deposit for this customer. | No |
| `.chainUnsupported` | `deposit(currency:amount:from:)` with a wallet that `wallets(for:)` didn't list for the currency. Nothing opens. | No |
| `.cancelled` | The customer came back without answering, or another wallet request replaced this one. | Use `isRetryable` |

Before the customer approves, nothing has left the wallet:

| `kind` | Meaning | Try again |
| -- | -- | -- |
| `.invalidAmount` | The amount isn't valid for this currency. | No |
| `.amountBelowMinimum(minimum:)` | The amount is below the minimum deposit. `minimum` is the smallest accepted amount, when known. | No |
| `.insufficientBalance` | The wallet holds less than the amount. | No |
| `.insufficientFeeBalance` | Not enough SOL is left for the network fee. | No |
| `.previousDepositInProgress` | An earlier deposit is still being processed. | Yes |

After the customer approves:

| `kind` | Meaning | Try again |
| -- | -- | -- |
| `.transferExpired` | The approval took too long. Nothing left the wallet. | Yes |
| `.transferRejected` | The transfer was refused. Nothing left the wallet. | No |
| `.transferUnconfirmed(transactionSignature:)` | The transfer was sent but isn't confirmed yet. It may still arrive (at your own address, for a direct recipient), so ask the customer to check their wallet. | No |
| `.sweepLowBalance`, `.sweepFailed`, `.sweepTimedOut` | Same as Transfer Manually. Funds left the wallet. | No |

### Connect Exchange (Coinbase)

Nothing leaves the exchange until the 2FA code is accepted, so none of these errors mean funds moved.

| `kind` | Meaning | Try again |
| -- | -- | -- |
| `.exchangeAuthFailed` | The Coinbase sign-in failed, for example the customer denied access. | Yes: connect again |
| `.exchangeAuthTimedOut` | The Coinbase sign-in wasn't finished in time. | Yes: connect again |
| `.exchangeSessionExpired` | The exchange connection expired or was revoked. | No: offer "Connect again" |
| `.exchangeTwoFactorInvalid(attemptsRemaining:)` | Wrong 2FA code. `attemptsRemaining` is how many tries are left, when known. | Yes |
| `.exchangeTwoFactorExpired` | The 2FA code expired. | No: start the withdrawal again |
| `.exchangeTwoFactorAttemptsExhausted` | Too many wrong 2FA codes. | No: start the withdrawal again |
| `.exchangeWithdrawalPending` | Another withdrawal is still waiting for its code. | Yes, in about 2 minutes |
| `.exchangeUnsupportedRoute` | This network can't be used for this deposit. | No: choose another network |
| `.exchangeInsufficientFunds(maxSendable:)` | The balance doesn't cover the amount plus the network fee. `maxSendable` is the most that can be sent. | No: offer the maximum |
| `.chainUnsupported` | The chosen network has no matching deposit currency. | No: choose another network |
| `.exchangeRejected(_:)` | The exchange refused for another reason. The associated `ConnectExchangeErrorCode` says which (see below). | Only for `.unavailable` and `.rateLimited` |
| `.invalidConfiguration` | The Deposit Customer has no enabled Connect Exchange method. | No |

With `ExchangeDeposit` you rarely switch on these yourself, because `.failed(error, recovery:)` already lists the
actions to offer.

`.exchangeRejected` carries one of these `ConnectExchangeErrorCode` values. `localizedDescription` has the backend's
explanation when one is available, so you only need the codes for your own copy or analytics:

| Code | Meaning |
| -- | -- |
| `.accountRestricted` | Coinbase has restricted the customer's account. |
| `.idVerificationRequired` | The customer has to finish identity verification on Coinbase first. |
| `.travelRule` | Coinbase needs travel-rule information about the recipient for this withdrawal. |
| `.unsupportedAccountType` | This kind of Coinbase account can't withdraw. |
| `.assetDisabled` | Coinbase has disabled withdrawals of this asset. |
| `.belowMinimum` | Below Coinbase's minimum on this network. When `withdraw()` is refused for this, the SDK goes back to `.selecting` with `selection.validation == .belowMinimum` instead of failing. During the 2FA step it fails with `.startOver`. |
| `.invalidNetwork`, `.invalidAddress` | Coinbase rejected the network or the deposit address. Point the customer to support. |
| `.rateLimited`, `.unavailable` | Coinbase is busy or down. Retryable. |
| `.rejected` | Coinbase refused without a more specific reason. |
| `.unknown(raw)` | A newer code this SDK version doesn't know. `rawValue` keeps the backend's code. |

The session, 2FA, pending-withdrawal, route and funds codes never reach `.exchangeRejected`: they become the
dedicated kinds in the table above.

After the 2FA code is accepted, the funds have left the exchange. From there the deposit ends the same way as a
wallet deposit after approval: `.sweepLowBalance`, `.sweepFailed`, `.sweepTimedOut` (not processed within 5
minutes, 30 on Bitcoin), or `.transferUnconfirmed` (the deposit couldn't be followed to the end, so ask the customer to check their
Coinbase activity). In all of these cases the funds left the exchange.

### Any step

| `kind` | Meaning | Try again |
| -- | -- | -- |
| `.network`, `.timedOut` | Connection problem. | Yes |
| `.http(status:)` | The server answered with an error. A rejected (too old) SDK version also lands here. | Server errors only |
| `.invalidResponse` | The server's answer couldn't be read. | No |
| `.cancelled` | The customer came back from the wallet without answering, closed the Coinbase sign-in, or the request was cancelled. | Use `isRetryable` |

---

## API reference

Every public type lives in `MoonPayCommerceDeposit`. Calls that throw use typed throws (`throws(DepositError)`).
Enums that mirror backend values are open: unknown values decode to `.unknown(String)` instead of failing.

### Loading

| Symbol | Purpose |
| -- | -- |
| `DepositSession(token:client:)` | `@Observable` loader for one token. `phase`: `.idle` / `.loading` / `.ready(DepositCustomer)` / `.failed(DepositError)`. Also `customer`, `isRefreshing`, `refreshError`. |
| `session.load()` / `session.refresh()` | Load once (never throws) / reload while keeping the current data. |
| `DepositClient(environment:)` | One-off loading: `try await client.depositCustomer(token:)`. Defaults to `.production`. |
| `DepositEnvironment(baseURL:hostedPageURL:)`, `.production` | API root (`https://api.hel.io/v1` in production) and the hosted deposit page Rabby and OKX Wallet open (set automatically for production; without it they aren't offered). |

### `DepositCustomer`

| Member | Purpose |
| -- | -- |
| `id`, `customerId`, `token` | The Deposit Customer's id, your own id for the user, and its token. |
| `currencies: [Currency]` | Depositable currencies, in display order. |
| `blockchains: [BlockchainConfigBlockchain]` | Networks that have at least one currency, in display order. |
| `methods: [DepositFlowMethod]` | Methods (`.transfer`, `.connectWallet`, `.connectExchange`, …) with `enabled`, `order`, `title`, `badge`, `disabledReason`. |
| `blockchain(_:)`, `currencies(on:)` | Look up a network, or the currencies on it. |
| `minimumDepositUSD(on:)` | Minimum deposit in USD on a network (`MinimalUnitAmount?`). |
| `flow.urls.support` | Your support URL, when set. |
| `depositByTransfer(currency:)` | Transfer Manually task. |
| `transferLinkWallets(for:)`, `depositByTransfer(currency:amount:openingIn:)` | Transfer prefilled in MetaMask / Trust Wallet, or Rabby / OKX Wallet via the hosted deposit page. |
| `wallets(for:)`, `deposit(currency:amount:from:)` | Connect Wallet: list wallets, then run a deposit through one. |
| `connectWallet(_:)` | Connect Phantom / Solflare yourself and get a `ConnectedWallet`. |
| `connectExchange(_:signIn:presentationAnchor:)` | Connect Exchange: returns an `ExchangeDeposit`. |

### `DepositTask` and `DepositStatus`

| Member | Purpose |
| -- | -- |
| `DepositTask` | `ObservableObject`, `Identifiable`. `@Published status: DepositStatus`. |
| `run() async -> DepositResult` | Starts the deposit (if needed) and waits for the result (`.completed(receipt)` / `.failed(error)` / `.cancelled`). The result is discardable. |
| `cancel()` | Stops the deposit while nothing has been sent. Has no effect once funds are moving. |
| `DepositStatus` | `.idle`, `.preparing`, `.awaitingFunds(TransferDestination)`, `.awaitingSignature`, `.submitting`, `.sweeping(isRetrying:)`, `.completed(DepositReceipt)`, `.failed(DepositError)`, `.cancelled`. Has `isBusy` and `isTerminal`. |
| `TransferDestination` | `address`, `qrPayload`, `memo`, `currency`, `blockchain`, `remainingDue`. |
| `DepositReceipt` | `currencySymbol`, `blockchain`, `transactionSignature` (wallet and exchange deposits only). |

### Connect Wallet

| Symbol | Purpose |
| -- | -- |
| `MoonPayCommerceDepositSDK.configure(appURL:urlScheme:)` | Call once at launch, for Phantom and Solflare. |
| `MoonPayCommerceDepositSDK.handle(_:) -> Bool` | Pass every incoming URL. Returns `false` when the URL isn't a wallet reply. |
| `MoonPayCommerceDepositSDK.sdkVersion` | The SDK version. |
| `DepositWallet` | `id`, `name`, `walletScheme`, `installation` (`.installed` / `.notInstalled` / `.unknown`). |
| `TransferLinkWallet` | `.metaMask`, `.trust`, `.rabby`, `.okx`, `name`. |
| `WalletProvider` | `.phantom(appURL:urlScheme:)`, `.solflare(appURL:urlScheme:)`, `name`. |
| `ConnectedWallet` | `address`, `blockchain`, `currencies`, `balances() async throws -> [WalletBalance]`, `deposit(currency:amount:)`. |
| `WalletBalance` | `currency`, `balance`, `maxDepositable`. |

### Connect Exchange

| Symbol | Purpose |
| -- | -- |
| `ExchangeProvider.coinbase` | The exchange to connect. |
| `ExchangeSignIn` | `.sheet` (default) or `.external` (preview). |
| `ExchangeDeposit` | `@Observable`. `state: ExchangeDepositState`. Actions: `connect()`, `disconnect()`, `selectAccount(id:)`, `selectBlockchain(_:)`, `setAmount(_:)`, `useMax()`, `withdraw()`, `selectTwoFactorCodeType(_:)`, `submitTwoFactor(code:)`, `resendTwoFactor()`, `startOver()`, `recover(_:)`. |
| `ExchangeDepositState` | `.idle`, `.authenticating`, `.loadingAccounts`, `.selecting(ExchangeSelection)`, `.withdrawing`, `.verifyingTwoFactor(ExchangeTwoFactorChallenge)`, `.depositing(DepositTask)`, `.failed(DepositError, recovery: [ExchangeRecovery])`. |
| `ExchangeSelection` | `accounts`, `selectedAccount`, `supportedBlockchains`, `selectedBlockchain`, `amount`, `max`, `validation`, `customerDisabledReason`, `canWithdraw`, `isSelectable(_:)`. |
| `CoinbaseAccount` | `id`, `name`, `currency`, `balance`, `balanceUsd`, `type`, `maxSendable`, `estimatedNetworkFee`, `supportedBlockchains`, `targetBlockchain`, `targetCurrencyId`, `decimals`, `balanceMinimalUnit`, `quotable`, `disabledReason`, `isDepositable`. Routing fields are nil (`supportedBlockchains` empty) when the backend didn't send them. |
| `TwoFactorCodeType` | `.sms` (7 digits, can be resent) or `.totp` (6 digits, authenticator app). |
| `CoinbaseAccountDisabledReason` | `.depositCustomerDisabled`, `.noRoute`, `.withdrawalsDisabled`, `.belowMinimum`, `.unknown(String)`. |
| `ExchangeAmountValidation` | `.empty`, `.invalid`, `.aboveMax`, `.belowMinimum`; `message` is English copy (nil for `.empty`). |
| `ExchangeTwoFactorChallenge` | `withdrawalId`, `codeType`, `codeLength`, `attemptsRemaining`, `showsAttemptsWarning`, `expiresAt`, `outcomeUnknown`, `lastError`, `isSubmitting`, `isResending`, `resendAvailableAt`, `sanitizedCode(_:)`, `canSubmit(code:at:)`, `canResend(at:)`, `isExpired(at:)`, `expiryRemainingSecs(at:)`. |
| `ConnectExchangeErrorCode` | Payload of `DepositError.Kind.exchangeRejected`. Open enum with `rawValue` (the backend's code). |
| `ExchangeRecovery` | `.reconnect`, `.retry`, `.startOver`, `.chooseAnotherNetwork`, `.useMax`. |

### Models

| Symbol | Purpose |
| -- | -- |
| `Currency` | `id`, `symbol`, `name`, `decimals`, `blockchain`, `isNative`, `mintAddress`, `iconURL`. |
| `BlockchainConfigBlockchain` | `symbol`, `displayName`, `iconURL`, `evmChainId`, `explorerURL(txHash:)`. |
| `BlockchainSymbol` | Open string type for a network (`rawValue`). |
| `MinimalUnitAmount` | `minimalUnit`, `decimals`, `init?(decimal:decimals:)`, `decimalString`. |
| `DepositError` | `kind`, `isRetryable`, `fundsMayHaveMoved`, `localizedDescription`. |

## Integration checklist

These are the rules a correct integration follows. They're useful for code review, and for AI coding agents
generating integration code.

1. **Create the token on your backend only.** The Secret API Key never goes in the app.
2. **Credit customers only from webhooks.** The SDK's `.completed` status is for the UI only.
3. **Hold the task for as long as the screen is shown.** Use `@StateObject` for `DepositTask` and `@State` for
   `DepositSession` and `ExchangeDeposit`, and start tasks with `.task { await task.run() }`. Releasing the task stops
   the deposit.
4. **Block leaving while `status.isBusy`.** Hide the back button or use `interactiveDismissDisabled`.
5. **Include a `default` case** in every `switch` over `DepositStatus`, `ExchangeDepositState` and the other SDK
   enums. Future versions may add cases.
6. **Use `MinimalUnitAmount(decimal:decimals:)` for user input,** after converting the locale's decimal separator to
   `.`. Never build amounts from `Double`.
7. **Honor `fundsMayHaveMoved`.** When it's true, don't offer another deposit.
8. **Connect Wallet setup:** a URL type in Info.plist, `configure(appURL:urlScheme:)` at launch, `handle(_:)` in
   `onOpenURL`, and optionally `LSApplicationQueriesSchemes` for `installation`.
9. **Gate methods on `customer.methods`.** Offer Connect Exchange only when `.connectExchange` is enabled, and Connect
   Wallet only when `.connectWallet` is enabled, with wallets only from `customer.wallets(for:)`.
10. **Everything runs on the main actor.** `DepositSession`, `ExchangeDeposit` and the deposit calls are
    `@MainActor`.

## Testing

There's no test network. The SDK works with real funds on production, so test with small amounts. A staging
environment, also with real funds, is available on request from commerce@moonpay.com. To point the SDK at it:

```swift
// hostedPageURL: staging's deposit page, needed for Rabby and OKX Wallet (they're hidden without it)
let client = DepositClient(environment: DepositEnvironment(baseURL: stagingBaseURL, hostedPageURL: stagingPageURL))
let session = DepositSession(token: token, client: client)
```

For SwiftUI previews and unit tests of your own views, `DepositCustomer`, `ExchangeSelection`,
`ExchangeTwoFactorChallenge`, `CoinbaseAccount`, `TransferDestination` and the models all have public initializers.

Things worth trying for Connect Exchange (you need a Coinbase account holding a few USDC):

- A deposit on the default network, then one on another network (for example, USDC on Base).
- Closing the Coinbase sheet, then connecting again.
- Leaving the app during 2FA and coming back.
- Entering wrong codes until the attempts run out, then "Start over".
- Waiting 10 minutes before withdrawing: the connection expires, and "Reconnect" brings the selection back.

## Support

Email commerce@moonpay.com. Every request the SDK sends includes the SDK version (`MoonPayCommerceDepositSDK.sdkVersion`);
include it when you report an issue.
