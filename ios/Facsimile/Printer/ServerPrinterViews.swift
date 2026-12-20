import SwiftUI
import UIKit

/// ADD BY SERVER: says what it does, then claims the printer and shows its
/// setup. docs/plans/2026-12-20-epson-server-direct-print.md, decision 10.
struct AddByServerView: View {
    @Environment(Machine.self) private var machine
    @State private var added: ServerPrinter?
    @State private var adding = false
    @State private var error: String?

    var body: some View {
        Group {
            if let added {
                ServerPrinterView(id: added.id, justAdded: true)
            } else {
                Form {
                    Section {
                        Button(adding ? "ADDING" : "ADD EPSON TM-M30III") { Task { await add() } }
                            .disabled(adding)
                            .accessibilityIdentifier("server-printer-confirm")
                    } footer: {
                        Text(ServerPrinterSetup.explanation)
                    }
                    if let error {
                        Section { Text(error).accessibilityIdentifier("server-printer-error") }
                    }
                }
                .font(.body.monospaced())
                .navigationTitle("ADD BY SERVER")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    private func add() async {
        adding = true
        error = nil
        defer { adding = false }
        do {
            added = try await machine.addServerPrinter()
        } catch {
            self.error = ServerPrinterFailure.from(error).errorDescription
        }
    }
}

/// A printer by server's page: its status, what to type into its Web Config
/// page, the duplicate offer, and REMOVE.
struct ServerPrinterView: View {
    @Environment(Machine.self) private var machine
    @Environment(\.dismiss) private var dismiss
    var id: String
    var justAdded = false
    @State private var copied: String?
    @State private var stopped = false

    var body: some View {
        Form {
            if let p = machine.serverPrinters.printer(id) {
                page(p)
            }
        }
        .font(.body.monospaced())
        .navigationTitle(machine.serverPrinters.printer(id)?.name ?? ServerPrinterSetup.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await machine.refreshServerPrinters() }
    }

    @ViewBuilder private func page(_ p: ServerPrinter) -> some View {
        Section {
            LabeledContent("CONNECTION", value: "BY SERVER")
            LabeledContent("STATUS", value: machine.serverPrinters.status(p.id))
                .accessibilityIdentifier("server-printer-status")
        } footer: {
            Text(justAdded ? "ADDED. NOW SET UP THE PRINTER." : "IT PRINTS EVERY FAX TO THIS ACCOUNT, WITHOUT THIS PHONE.")
        }
        let duplicates = ServerPrinterSetup.duplicates(machine.printer.printers, isDefault: machine.printer.isDefault)
        if !duplicates.isEmpty && !stopped {
            Section {
                Button("STOP PRINTING FROM THIS PHONE") {
                    for d in duplicates {
                        if machine.printer.isDefault(d.id) { machine.printer.setDefault(nil) }
                        machine.setPrinterEnabled(d.id, false)
                    }
                    stopped = true
                }
                .accessibilityIdentifier("server-printer-stop-local")
            } footer: {
                Text(ServerPrinterSetup.duplicateNote)
            }
        }
        Section {
            copyRow("URL", ServerPrinterSetup.url(server: p.server), id: "url")
            copyRow("ID", p.epsonID, id: "id")
            LabeledContent("INTERVAL", value: "\(ServerPrinterSetup.interval)")
            LabeledContent("SERVER AUTHENTICATION", value: "ON")
        } header: {
            Text("SERVER DIRECT PRINT")
        } footer: {
            Text("THE ID IS THE PRINTER'S KEY TO THIS ACCOUNT. KEEP IT TO YOURSELF.")
        }
        Section {
            ForEach(Array(ServerPrinterSetup.steps.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(i + 1).")
                        .foregroundStyle(.secondary)
                    Text(step)
                }
                .font(.footnote.monospaced())
            }
        } header: {
            Text("ON THE PRINTER")
        }
        Section {
            Button("REMOVE", role: .destructive) {
                machine.serverPrinters.remove(p.id)
                dismiss()
            }
            .accessibilityIdentifier("server-printer-remove")
        } footer: {
            Text("REMOVES IT FROM THIS PHONE ONLY. IT STAYS ON THE ACCOUNT AND KEEPS PRINTING UNTIL SERVER DIRECT PRINT IS TURNED OFF ON THE PRINTER.")
        }
    }

    private func copyRow(_ label: String, _ value: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label).foregroundStyle(.secondary)
                Spacer()
                Button(copied == id ? "COPIED" : "COPY") {
                    UIPasteboard.general.string = value
                    copied = id
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("server-printer-copy-\(id)")
            }
            Text(value)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .accessibilityIdentifier("server-printer-\(id)")
        }
    }
}
