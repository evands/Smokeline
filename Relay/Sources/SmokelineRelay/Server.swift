import Foundation
import GrillKit
import Hummingbird

/// Rejects requests that do not carry the relay's secret.
struct TokenAuth<Context: RequestContext>: RouterMiddleware {
    let token: String

    func handle(_ request: Request, context: Context,
                next: (Request, Context) async throws -> Response) async throws -> Response {
        guard let given = request.headers[.authorization], given == "Bearer \(token)" else {
            throw HTTPError(.unauthorized)
        }
        return try await next(request, context)
    }
}

private func json<T: Encodable>(_ value: T) throws -> Response {
    let data = try JSONEncoder().encode(value)
    return Response(status: .ok, headers: [.contentType: "application/json"],
                    body: .init(byteBuffer: ByteBuffer(bytes: data)))
}

private func body<T: Decodable>(_ type: T.Type, from request: Request) async throws -> T {
    let buffer = try await request.body.collect(upTo: 64 * 1024)
    do {
        return try JSONDecoder().decode(type, from: Data(buffer.readableBytesView))
    } catch {
        throw HTTPError(.badRequest, message: "The request body is not valid: \(error)")
    }
}

private struct TestAlertRequest: Decodable {
    var level: AlertLevel
}

private struct TimerID: Decodable {
    var id: String
}

private func timerError(_ error: Error) -> Error {
    switch error as? RelayCore.TimerProblem {
    case .noSuchPreset: return HTTPError(.notFound, message: "That saved timer no longer exists.")
    case .noSuchTimer: return HTTPError(.notFound, message: "That timer is no longer running.")
    case .incomplete: return HTTPError(.badRequest, message: "A timer needs a name and a length.")
    case .tooMany: return HTTPError(.badRequest, message: "Too many timers are running. Stop one first.")
    case nil: return error
    }
}

private func pairingError(_ error: Error) -> Error {
    switch error as? PairingDesk.Problem {
    case .tooSoon(let seconds):
        return HTTPError(.tooManyRequests, message: "Another pairing request was just made. Try again in \(seconds) seconds.")
    case .expired:
        return HTTPError(.gone, message: "That code has expired. Start again.")
    case .wrongCode(let left):
        return HTTPError(.forbidden, message: "That is not the code on the Mac. \(left) \(left == 1 ? "try" : "tries") left.")
    case .locked:
        return HTTPError(.forbidden, message: "Too many wrong codes. Start again.")
    case .paused(let seconds):
        return HTTPError(.tooManyRequests,
                         message: "Too many wrong codes. Pairing is paused for \(max(1, (seconds + 59) / 60)) minutes.")
    case nil:
        return error
    }
}

private struct GrillName: Codable {
    var name: String
}

private struct Count: Encodable {
    var delivered: Int
}

func makeRouter(core: RelayCore, token: String) -> Router<BasicRequestContext> {
    let router = Router()
    router.get("health") { _, _ in "ok" }

    // Pairing is how a phone gets the secret, so these two cannot ask for it.
    // The code shown on this computer's screen is what protects them.
    let pairing = router.group("pair")

    pairing.post("request") { request, _ in
        let asked = try await body(Pairing.Request.self, from: request)
        do { return try json(try await core.pairRequest(asked)) } catch { throw pairingError(error) }
    }

    pairing.post("confirm") { request, _ in
        let confirmation = try await body(Pairing.Confirmation.self, from: request)
        do { return try json(try await core.pairConfirm(confirmation)) } catch { throw pairingError(error) }
    }

    let api = router.group("v1").add(middleware: TokenAuth(token: token))

    api.get("state") { _, _ in try json(await core.state()) }

    api.get("history") { request, _ in
        let since = request.uri.queryParameters["since"].flatMap { Int(String($0)) } ?? 0
        return try json(await core.history(since: since))
    }

    api.put("config") { request, _ in
        try json(await core.setConfig(try await body(CookConfig.self, from: request)))
    }

    api.post("command") { request, _ in
        let command = try await body(GrillCommand.self, from: request)
        do {
            try await core.command(command)
        } catch let error as GrillCommand.Invalid {
            throw HTTPError(.badRequest, message: error.localizedDescription)
        } catch {
            throw HTTPError(.badGateway, message: "The grill did not take the command: \(error.localizedDescription)")
        }
        return Response(status: .noContent)
    }

    api.put("grill") { request, _ in
        let asked = try await body(GrillName.self, from: request)
        do {
            return try json(GrillName(name: try await core.setGrillName(asked.name)))
        } catch is RelayCore.NameProblem {
            throw HTTPError(.badRequest, message: "The grill needs a name.")
        }
    }

    api.put("timers/presets") { request, _ in
        try json(await core.setPresets(try await body([TimerPreset].self, from: request)))
    }

    api.post("timers/start") { request, _ in
        let start = try await body(TimerStart.self, from: request)
        do { return try json(try await core.startTimer(start)) } catch { throw timerError(error) }
    }

    api.post("timers/stop") { request, _ in
        let id = try await body(TimerID.self, from: request).id
        do { try await core.stopTimer(id: id) } catch { throw timerError(error) }
        return Response(status: .noContent)
    }

    api.post("timers/reset") { request, _ in
        let id = try await body(TimerID.self, from: request).id
        do { return try json(try await core.resetTimer(id: id)) } catch { throw timerError(error) }
    }

    api.post("devices") { request, _ in
        await core.register(try await body(DeviceRegistration.self, from: request))
        return Response(status: .noContent)
    }

    api.post("test-alert") { request, _ in
        try json(Count(delivered: await core.testAlert(level: try await body(TestAlertRequest.self, from: request).level)))
    }

    return router
}
