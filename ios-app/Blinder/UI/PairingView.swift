import SwiftUI

/// Connects the phone to a Blinder server: scan the QR code from the dashboard, or type the
/// address and the 6-digit code shown under it.
struct PairingView: View {
    @Environment(AppModel.self) private var model
    @State private var showScanner = false
    @State private var server = ""
    @State private var code = ""
    @State private var pairing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Open the Blinder dashboard on your computer, choose Pair a phone, then scan the code it shows.")
                        .font(.body)
                    if QRScannerView.isAvailable {
                        Button {
                            showScanner = true
                        } label: {
                            Label("Scan pairing code", systemImage: "qrcode.viewfinder")
                                .font(.title3.bold())
                                .frame(maxWidth: .infinity, minHeight: 60)
                        }
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(.black)
                    }
                }

                Section("Or type it in") {
                    TextField("Server address, for example http://192.168.1.20:8000", text: $server)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("pairing.server")
                    TextField("6-digit code", text: $code)
                        .keyboardType(.numberPad)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("pairing.code")
                    Button(action: pairManually) {
                        Group {
                            if pairing {
                                Text("Pairing…")
                            } else {
                                Text("Pair")
                            }
                        }
                        .font(.title3.bold())
                        .frame(maxWidth: .infinity, minHeight: 60)
                    }
                    .disabled(PairingLink(server: server, code: code) == nil || pairing)
                    .accessibilityIdentifier("pairing.submit")
                }

                if let notice = model.notice {
                    Section {
                        Text(notice)
                            .font(.body.bold())
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                }
            }
            .navigationTitle(Text("Pair with your server"))
            .sheet(isPresented: $showScanner) {
                QRScannerView { payload in
                    showScanner = false
                    if let link = PairingLink(string: payload) {
                        pair(link)
                    }
                }
                .ignoresSafeArea()
                .accessibilityLabel(Text("Camera viewfinder for the pairing code"))
            }
        }
    }

    private func pairManually() {
        guard let link = PairingLink(server: server, code: code) else { return }
        pair(link)
    }

    private func pair(_ link: PairingLink) {
        pairing = true
        Task {
            await model.pair(with: link)
            pairing = false
        }
    }
}
