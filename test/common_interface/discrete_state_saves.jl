using Sundials, Test
import SciMLBase
import SymbolicIndexingInterface as SII

struct SaveRecorder
    slots::Vector{Tuple{Union{Nothing, Int}, Float64, Float64, Bool}}
    enabled::Bool
    starts::Vector{Tuple{Float64, Float64}}
end
SaveRecorder(slots, enabled) = SaveRecorder(slots, enabled, Tuple{Float64, Float64}[])

SII.symbolic_container(::SaveRecorder) = SII.SymbolCache([:x], [:p], :t)
function SciMLBase.create_parameter_timeseries_collection(sys::SaveRecorder, ps, tspan)
    return sys.enabled && ps[1] >= 0 ? SII.ParameterTimeseriesCollection((), copy(ps)) : nothing
end

function Sundials.save_discrete_start!(sys::SaveRecorder, integ)
    push!(sys.starts, (integ.sol.t[1], integ.p[1]))
    return nothing
end

function Sundials.save_discrete_state!(sys::SaveRecorder, integ, i, finalizing)
    if i !== nothing
        @test i == lastindex(integ.sol.u) == lastindex(integ.sol.t)
    end
    time = i === nothing ? integ.t : integ.sol.t[i]
    push!(sys.slots, (i, time, integ.p[1], finalizing))
    return nothing
end

@testset "Discrete state saves" for alg in (CVODE_BDF(), CVODE_Adams(), ARKODE()),
        enabled in (false, true), forced in (false, true)
    sys = SaveRecorder(Tuple{Union{Nothing, Int}, Float64, Float64, Bool}[], enabled)
    f = ODEFunction((du, u, p, t) -> (du[1] = -u[1]; nothing); sys)
    prob = ODEProblem(f, [1.0], (0.0, 0.5), [2.0])
    function finish(c, u, t, integ)
        integ.p[1] = 4.0
        forced && savevalues!(integ, true)
        integ.p[1] = 6.0
        forced && savevalues!(integ, true)
        integ.p[1] = 8.0
        return nothing
    end
    cb = DiscreteCallback((u, t, i) -> false, identity; finalize = finish)
    integ = init(
        prob, alg; callback = cb, saveat = [0.125, 0.25], save_start = true,
        save_everystep = false, save_end = true
    )
    sol = solve!(integ)
    @test successful_retcode(sol)
    @test sol.t == (forced ? [0.0, 0.125, 0.25, 0.5, 0.5] : [0.0, 0.125, 0.25, 0.5])
    @test sys.starts == (enabled ? [(0.0, 2.0)] : [])
    expected = [(2, 0.125, 2.0, false), (3, 0.25, 2.0, false)]
    if forced
        append!(expected, [(4, 0.5, 4.0, true), (5, 0.5, 6.0, true)])
    else
        push!(expected, (4, 0.5, 8.0, true))
    end
    @test sys.slots == (enabled ? expected : [])
    empty!(sys.slots)
    next = lastindex(sol.t) + 1
    reinit!(integ; t0 = 0.5, tf = 1.0, erase_sol = false, saveat = Float64[])
    savevalues!(integ, true)
    @test sys.slots == (enabled ? [(nothing, 0.5, 8.0, false), (next, 0.5, 8.0, false)] : [])
    @test sys.starts == (enabled ? [(0.0, 2.0)] : [])
    if enabled
        history = SII.get_parameter_timeseries_collection(integ.sol)
        @test SII.parameter_values(history) == [2.0]
        t, times, states = integ.t, copy(integ.sol.t), deepcopy(integ.sol.u)
        integ.p[1] = -1.0
        @test_throws ArgumentError reinit!(integ; t0 = 0.75, tf = 1.0)
        @test (integ.t, integ.sol.t, integ.sol.u) == (t, times, states)
        @test SII.get_parameter_timeseries_collection(integ.sol) === history
        integ.p[1] = 7.0
        empty!(sys.slots)
        reinit!(integ; t0 = 0.75, tf = 1.0, erase_sol = true, reinit_callbacks = false)
        @test isempty(sys.slots)
        @test sys.starts == [(0.0, 2.0), (0.75, 7.0)]
        fresh = SII.get_parameter_timeseries_collection(integ.sol)
        @test SII.parameter_values(fresh) == [7.0]
        @test SII.parameter_values(history) == [2.0]
        # A previously inactive clock can also become active at a restart.
        inactive = init(remake(prob; p = [-1.0]), alg)
        inactive.p[1] = 7.0
        @test_throws ArgumentError reinit!(inactive)
    end
end

@testset "Saving the live state on a restart" for alg in (CVODE_BDF(), CVODE_Adams())
    sys = SaveRecorder(Tuple{Union{Nothing, Int}, Float64, Float64, Bool}[], true)
    f = ODEFunction((du, u, p, t) -> (du[1] = -u[1]; nothing); sys)
    prob = ODEProblem(f, [1.0], (0.0, 0.5), [2.0])
    integ = init(prob, alg; save_start = true, save_end = false, save_everystep = false)
    reinit!(integ, integ.u; reinit_callbacks = false)
    @test sys.starts == [(0.0, 2.0), (0.0, 2.0)]
    @test integ.sol.u[1] !== integ.u
    sol = solve!(integ)
    @test successful_retcode(sol)
    @test sol.t == [0.0]
    @test sol.u == [[1.0]]
    @test integ.u[1] < 1.0
end

@testset "Restart without an initial save" for alg in (CVODE_BDF(), CVODE_Adams(), ARKODE())
    sys = SaveRecorder(Tuple{Union{Nothing, Int}, Float64, Float64, Bool}[], true)
    f = ODEFunction((du, u, p, t) -> (du[1] = -u[1]; nothing); sys)
    prob = ODEProblem(f, [1.0], (0.0, 0.5), [2.0])
    integ = init(prob, alg; save_start = false)
    @test isempty(sys.slots)
    @test isempty(sys.starts)
    reinit!(integ; t0 = 0.125, reinit_callbacks = false)
    @test isempty(sys.slots)
    @test isempty(sys.starts)
end

@testset "Save before callback initialization" for alg in (
        CVODE_BDF(), CVODE_Adams(), ARKODE(), ARKODE(Sundials.Explicit()),
    )
    sys = SaveRecorder(Tuple{Union{Nothing, Int}, Float64, Float64, Bool}[], true)
    f = ODEFunction((du, u, p, t) -> fill!(du, 0.0); sys)
    prob = ODEProblem(f, [1.0], (0.0, 0.5), [2.0])
    function bump(c, u, t, integ)
        integ.p[1] += 1
        return nothing
    end
    cb = DiscreteCallback((u, t, i) -> false, identity; initialize = bump)
    integ = init(prob, alg; callback = cb, save_start = true, dense = false)
    @test integ.sol.t == [0.0, 0.0]
    @test sys.starts == [(0.0, 2.0)]
    @test sys.slots == [(2, 0.0, 3.0, false)]
    empty!(sys.starts)
    empty!(sys.slots)
    integ.p[1] = 5.0
    reinit!(integ, [1.0]; erase_sol = true, reinit_callbacks = true)
    @test integ.sol.t == [0.0, 0.0]
    @test sys.starts == [(0.0, 5.0)]
    @test sys.slots == [(2, 0.0, 6.0, false)]
end

struct RestartClock
    spans::Vector{Tuple{Float64, Float64}}
end
RestartClock() = RestartClock(Tuple{Float64, Float64}[])
SII.symbolic_container(::RestartClock) = SII.SymbolCache([:x], [:p], :t)
Sundials.cvode_native_clock(::RestartClock, ps) = true
function SciMLBase.create_parameter_timeseries_collection(sys::RestartClock, ps, tspan)
    push!(sys.spans, tspan)
    clock = SciMLBase.DiffEqArray(Vector{Float64}[], eltype(tspan)[])
    return SII.ParameterTimeseriesCollection((clock,), copy(ps))
end

@testset "CVODE restarts with a native clock" for alg in (CVODE_BDF(), CVODE_Adams()),
        T in (Float32, Float64), with_clock in (false, true)
    rhs! = (du, u, p, t) -> (du[1] = -u[1]; nothing)
    # CVODE calls the RHS with Float64 time even for a Float32 problem.
    F = ODEFunction{true, SciMLBase.FullSpecialize}
    f = with_clock ? F(rhs!; sys = RestartClock()) : F(rhs!)
    prob = ODEProblem(f, [1.0], (zero(T), T(0.5)), [2.0])
    integ = init(
        prob, alg; tstops = T[0.125], saveat = T[0.25], save_start = true,
        save_end = true, save_everystep = false
    )
    first_run = solve!(integ)
    @test successful_retcode(first_run)
    @test first_run.prob.tspan === prob.tspan
    if with_clock
        @test f.sys.spans == [(0.0, 0.5)]
    end
    @test first_run.t == [0.0, 0.25, 0.5]
    reinit!(integ)
    second_run = solve!(integ)
    @test successful_retcode(second_run)
    @test second_run.t == [0.0, 0.25, 0.5]
    @test second_run.u[end][1] ≈ exp(-0.5) rtol = 0.005
    if with_clock
        history = SII.get_parameter_timeseries_collection(second_run)
        @test eltype(SII.current_time(history[1])) === Float64
        @test history !== SII.get_parameter_timeseries_collection(first_run)
    end
    reinit!(integ; t0 = 0.5, tf = 1.0, erase_sol = false, tstops = [0.625], saveat = [0.75])
    continued = solve!(integ)
    @test successful_retcode(continued)
    @test continued.t == [0.0, 0.25, 0.5, 0.75, 1.0]
end

@testset "CVODE schedules restarts at native precision" for alg in (CVODE_BDF(), CVODE_Adams()),
        erase_sol in (false, true)
    rhs! = (du, u, p, t) -> (du[1] = 1.0; nothing)
    sys = RestartClock()
    f = ODEFunction{true, SciMLBase.FullSpecialize}(rhs!; sys)
    prob = ODEProblem(f, [1.0], (0.0f0, 0.5f0), [2.0])
    integ = init(
        prob, alg; save_start = true, save_end = true, save_everystep = false
    )
    @test successful_retcode(solve!(integ))
    t0 = 0.5
    tf = t0 + 2.0^-27
    reinit!(integ, [1.5]; t0, tf, erase_sol)
    if erase_sol
        @test last(sys.spans) == (t0, tf)
    end
    SciMLBase.save_discretes!(integ.sol, integ.t, [2.0], 1)
    short = solve!(integ)
    SciMLBase.save_discretes!(short, integ.t, [3.0], 1)
    history = SII.get_parameter_timeseries_collection(short)
    @test SII.current_time(history[1]) == [t0, tf]
    @test history[1].u == [[2.0], [3.0]]
    @test successful_retcode(short)
    @test last(short.t) == tf
    @test last(short.u)[1] ≈ 1.5 + (tf - t0) atol = 1.0e-12
    t0 = 1.0 - 2.0^-26
    reinit!(integ, [1.0 + t0]; t0, tf = 1.5, erase_sol, saveat = [1.0], tstops = [1.0])
    sol = solve!(integ)
    @test successful_retcode(sol)
    @test sol.t[(end - 1):end] == [1.0, 1.5]
    @test sol.u[end] ≈ [2.5]
end

@testset "CVODE preserves resolvable stops on each clock" for alg in (CVODE_BDF(), CVODE_Adams()),
        native in (true, false), direction in (-1, 1), mode in (:cached, :dynamic, :discontinuity)
    rhs! = (du, u, p, t) -> (du[1] = 1.0; nothing)
    F = ODEFunction{true, SciMLBase.FullSpecialize}
    f = native ? F(rhs!; sys = RestartClock()) : F(rhs!)
    tf = direction > 0 ? 1.0f0 : 0.0f0
    prob = ODEProblem(f, [1.0], (0.5f0, tf), [2.0])
    nearby = native ? 0.5 + direction * 2.0^-27 : nextfloat(0.5f0, direction)
    redundant = nextfloat(0.5, direction)
    integ = init(
        prob, alg; tstops = mode === :cached ? [redundant, nearby] : [nearby],
        d_discontinuities = mode === :discontinuity ? [redundant] : Float64[],
        save_start = true, save_end = true, save_everystep = true
    )
    for erase_sol in (nothing, true, false)
        erase_sol === nothing || reinit!(integ; erase_sol)
        mode === :dynamic && SciMLBase.add_tstop!(integ, redundant)
        from = length(integ.sol.t) + 1
        sol = solve!(integ)
        @test successful_retcode(sol)
        @test nearby in sol.t[from:end]
        @test integ.t == last(sol.t) == tf
    end
end

@testset "A close stop after a successful step is still reachable" for alg in (
            CVODE_BDF(), CVODE_Adams(),
        ), modified in (false, true)
    rhs! = (du, u, p, t) -> (du[1] = 0.0; nothing)
    f = ODEFunction{true, SciMLBase.FullSpecialize}(rhs!)
    prob = ODEProblem(f, [1.0], (-Float32(2.0^-54), 1.0f0))
    integ = init(prob, alg; dt = 0.5f0, dense = false)
    step!(integ)
    @test integ.t == prevfloat(0.5)
    SciMLBase.add_tstop!(integ, 0.5)
    @test first(integ.opts.tstops) == 0.5
    if modified
        integ.u[1] = 2.0
        SciMLBase.derivative_discontinuity!(integ, true)
    end
    step!(integ)
    @test integ.t == 0.5
end

@testset "The initial native stop fires its callback" for alg in (CVODE_BDF(), CVODE_Adams()), mode in (:cached, :dynamic), dt in (nothing, 0.25f0)
    rhs! = (du, u, p, t) -> (du[1] = 0.0; nothing)
    F = ODEFunction{true, SciMLBase.FullSpecialize}
    prob = ODEProblem(F(rhs!; sys = RestartClock()), [1.0], (0.5f0, 1.0f0), [2.0])
    stop = nextfloat(0.5)
    cb = DiscreteCallback((u, t, i) -> t == stop, i -> (i.u[1] += 1.0); save_positions = (false, false))
    integ = init(prob, alg; callback = cb, dt, tstops = mode === :cached ? [stop] : Float64[], saveat = [stop], save_end = true)
    for erase_sol in (nothing, true, false)
        erase_sol === nothing || reinit!(integ, [1.0]; erase_sol)
        mode === :dynamic && SciMLBase.add_tstop!(integ, stop)
        @test first(integ.opts.tstops) == stop
        sol = solve!(integ)
        @test successful_retcode(sol)
        @test sol.t[end] == 1.0
        @test sol.u[end] == [2.0]
    end
end

@testset "Dynamic stops follow heap precision after reset" for alg in (CVODE_BDF(), CVODE_Adams())
    rhs! = (du, u, p, t) -> (du[1] = 0.0; nothing)
    f = ODEFunction{true, SciMLBase.FullSpecialize}(rhs!)
    prob = ODEProblem(f, [1.0], (-Float32(2.0^-54), 1.0f0))
    cb = DiscreteCallback((u, t, i) -> t == prevfloat(0.5), i -> (i.u[1] += 1.0); save_positions = (false, false))
    integ = init(prob, alg; dt = 0.5f0, dense = false, callback = cb)
    step!(integ)
    @test integ.t == prevfloat(0.5)
    @test integ.u == [2.0]
    SciMLBase.add_tstop!(integ, nextfloat(0.5))
    @test first(integ.opts.tstops) == 0.5f0
    step!(integ)
    @test integ.t == 0.5
end

@testset "A native clock reaches an adjacent endpoint" for alg in (CVODE_BDF(), CVODE_Adams()), dt in (nothing, 0.125f0)
    rhs! = (du, u, p, t) -> (du[1] = 0.0; nothing)
    F = ODEFunction{true, SciMLBase.FullSpecialize}
    prob = ODEProblem(F(rhs!; sys = RestartClock()), [1.0], (0.0f0, 1.0f0), [2.0])
    stop = prevfloat(1.0)
    cb = DiscreteCallback((u, t, i) -> t == stop || t == 1.0, i -> (i.u[1] += 1.0); save_positions = (false, false))
    integ = init(prob, alg; callback = cb, dt, tstops = [stop], dense = false)
    sol = solve!(integ)
    @test successful_retcode(sol)
    @test last(sol.t) == 1.0
    @test integ.u == [3.0]
    for erase_sol in (true, false)
        t0 = 0.5
        s = nextfloat(t0)
        tf = nextfloat(s)
        reinit!(integ, [1.0]; t0, tf, erase_sol, tstops = [s])
        from = length(integ.sol.t) + 1
        sol = solve!(integ)
        @test successful_retcode(sol)
        @test s in sol.t[from:end]
        @test last(sol.t) == tf
    end
end

@testset "An iterator stop at the current time stays visible" for alg in (CVODE_BDF(), CVODE_Adams()), T in (Float32, Float64)
    rhs! = (du, u, p, t) -> (du[1] = 0.0; nothing)
    f = ODEFunction{true, SciMLBase.FullSpecialize}(rhs!)
    prob = ODEProblem(f, [1.0], (zero(T), one(T)))
    integ = init(prob, alg; advance_to_tstop = true, stop_at_next_tstop = true)
    SciMLBase.add_tstop!(integ, integ.t)
    @test first(integ.opts.tstops) == 0.0
    step!(integ)
    @test integ.t == 0.0
end

@testset "CVODE restarts its step size after a discontinuity" for alg in (CVODE_BDF(), CVODE_Adams()), target in (0.5, 0.5 + 2.0^-27), native in (true, false)
    rhs! = (du, u, p, t) -> (du[1] = 0.0; nothing)
    F = ODEFunction{true, SciMLBase.FullSpecialize}
    f = native ? F(rhs!; sys = RestartClock()) : F(rhs!)
    prob = ODEProblem(f, [1.0], (0.0f0, 1.0f0), [2.0])
    cb = DiscreteCallback(
        (u, t, i) -> t == (native ? target : Float32(target)), i -> (i.u[1] += 1.0);
        save_positions = (false, false)
    )
    integ = init(prob, alg; callback = cb, tstops = [2.0^-600, target, nextfloat(target)])
    for erase_sol in (nothing, true, false)
        erase_sol === nothing || reinit!(integ, [1.0]; erase_sol)
        sol = solve!(integ)
        @test successful_retcode(sol)
        @test last(sol.t) == 1.0
        @test last(sol.u) == [2.0]
    end
end

mutable struct NarrowClock
    calls::Int
end
SII.symbolic_container(::NarrowClock) = SII.SymbolCache([:x], [:p], :t)
function SciMLBase.create_parameter_timeseries_collection(sys::NarrowClock, ps, tspan)
    sys.calls += 1
    eltype(tspan) === Float32 || throw(ArgumentError("clock requires Float32 endpoints"))
    clock = SciMLBase.DiffEqArray(Vector{Float64}[], Float32[])
    return SII.ParameterTimeseriesCollection((clock,), copy(ps))
end

@testset "CVODE preserves a Float32-only provider" for alg in (CVODE_BDF(), CVODE_Adams())
    rhs! = (du, u, p, t) -> (du[1] = 1.0; nothing)
    sys = NarrowClock(0)
    f = ODEFunction{true, SciMLBase.FullSpecialize}(rhs!; sys)
    prob = ODEProblem(f, [1.0], (0.0f0, 0.5f0), [2.0])
    integ = init(prob, alg)
    for restart in (false, true)
        restart && reinit!(integ)
        @test sys.calls == (restart ? 2 : 1)
        SciMLBase.save_discretes!(integ.sol, integ.t, [2.0], 1)
        @test successful_retcode(solve!(integ))
        history = SII.get_parameter_timeseries_collection(integ.sol)
        @test SII.current_time(history[1]) == Float32[0.0]
    end
    for erase_sol in (true, false)
        @test_throws ArgumentError reinit!(integ; t0 = 0.5, tf = 0.5 + 2.0^-27, erase_sol)
        @test integ.t == 0.5
        @test sys.calls == 2
    end
end

@testset "Interpolated state and clock timestamps agree" for alg in (CVODE_BDF(), CVODE_Adams())
    rhs! = (du, u, p, t) -> (du[1] = 1.0; nothing)
    f = ODEFunction{true, SciMLBase.FullSpecialize}(rhs!; sys = NarrowClock(0))
    prob = ODEProblem(f, [1.0], (0.0f0, 1.0f0), [2.0])
    integ = init(
        prob, alg; save_start = false, save_end = false, save_everystep = false,
        saveat = [0.5 - 2.0^-27]
    )
    for erase_sol in (nothing, true, false)
        erase_sol === nothing || reinit!(integ; erase_sol)
        SciMLBase.add_saveat!(integ, 0.75 - 2.0^-27)
        sol = solve!(integ)
        @test successful_retcode(sol)
        @test sol.t[(end - 1):end] == [0.5, 0.75]
        history = SII.get_parameter_timeseries_collection(sol)
        for t in sol.t[(end - 1):end]
            SciMLBase.save_discretes!(sol, t, [3.0], 1)
            @test last(SII.current_time(history[1])) == t
        end
    end
end

@testset "A stop and save on the same narrow clock" for alg in (CVODE_BDF(), CVODE_Adams()), with_clock in (true, false)
    rhs! = (du, u, p, t) -> (du[1] = 0.0; nothing)
    F = ODEFunction{true, SciMLBase.FullSpecialize}
    f = with_clock ? F(rhs!; sys = NarrowClock(0)) : F(rhs!)
    prob = ODEProblem(f, [1.0], (0.0f0, 1.0f0), [2.0])
    target = 0.5 - 2.0^-27
    cb = DiscreteCallback(
        (u, t, i) -> t >= target, i -> SciMLBase.terminate!(i);
        save_positions = (false, false)
    )
    integ = init(
        prob, alg; callback = cb, dt = 1.0f0, tstops = [target], saveat = with_clock ? [target] : [0.5f0],
        save_start = false, save_end = false, save_everystep = false, dense = false
    )
    for erase_sol in (nothing, true, false)
        erase_sol === nothing || reinit!(integ; erase_sol)
        sol = solve!(integ)
        @test sol.retcode == SciMLBase.ReturnCode.Terminated
        @test sol.t == (erase_sol === false ? [0.5, 0.5] : [0.5])
    end
end

@testset "CVODE prepares an immutable problem's native clock" for alg in (CVODE_BDF(), CVODE_Adams())
    rhs! = (du, u, p, t) -> (du[1] = 0.0; nothing)
    f = ODEFunction{true, SciMLBase.FullSpecialize}(rhs!; sys = RestartClock())
    prob = SciMLBase.ImmutableODEProblem{true}(f, [1.0], (0.0f0, 1.0f0), [2.0])
    integ = init(prob, alg; save_everystep = false)
    for restart in (false, true)
        restart && reinit!(integ)
        sol = solve!(integ)
        @test successful_retcode(sol)
        @test sol.prob.tspan === prob.tspan
        @test eltype(SII.current_time(SII.get_parameter_timeseries_collection(sol)[1])) == Float64
    end
end

@testset "A CVODE iterator reaches the next scheduled time" for alg in (CVODE_BDF(), CVODE_Adams()), direction in (-1, 1), dt in (nothing, 0.0, 0.25)
    rhs! = (du, u, p, t) -> (du[1] = 0.0; nothing)
    F = ODEFunction{true, SciMLBase.FullSpecialize}
    prob = ODEProblem(F(rhs!; sys = RestartClock()), [1.0], (0.5f0, direction > 0 ? 1.0f0 : 0.0f0), [2.0])
    stop = nextfloat(0.5, direction)
    cb = DiscreteCallback((u, t, i) -> t == stop, i -> (i.u[1] += 1.0); save_positions = (false, false))
    integ = init(prob, alg; callback = cb, dt = dt === nothing ? nothing : direction * dt, tstops = [stop], advance_to_tstop = true, stop_at_next_tstop = true, dense = false)
    for erase_sol in (nothing, true, false)
        erase_sol === nothing || reinit!(integ, [1.0]; erase_sol)
        step!(integ)
        @test integ.t == stop
        @test integ.u == [2.0]
        @test first(integ.opts.tstops) == direction * last(prob.tspan)
    end
end

@testset "A CVODE stop shorter than the minimum step" for alg in (CVODE_BDF(), CVODE_Adams())
    rhs! = (du, u, p, t) -> (du[1] = 0.0; nothing)
    F = ODEFunction{true, SciMLBase.FullSpecialize}
    prob = ODEProblem(F(rhs!; sys = RestartClock()), [1.0], (0.0f0, 1.0f0), [2.0])
    stop = 2.0^-600
    cb = DiscreteCallback((u, t, i) -> t == stop, i -> (i.u[1] += 1.0); save_positions = (false, false))
    integ = init(prob, alg; callback = cb, dtmin = 2 * stop, tstops = [stop], dense = false)
    sol = solve!(integ)
    @test successful_retcode(sol)
    @test stop in sol.t
    @test integ.u == [2.0]
    reinit!(integ, [1.0]; t0 = 0.0, tf = stop, tstops = Float64[])
    sol = solve!(integ)
    @test successful_retcode(sol)
    @test last(sol.t) == stop
    @test integ.u == [2.0]

    # Reaching the short stop temporarily relaxes dtmin and the initial step.
    # On the next ordinary interval, both settings must be restored so dtmin
    # still overrides a smaller dt and a larger dt is not lost to dtmin.
    for (dt, expected) in ((0.01, 0.1), (0.2, 0.2))
        integ = init(prob, alg; dt, dtmin = 0.1, tstops = [stop], dense = false)
        step!(integ)
        @test integ.t == stop
        reinit!(integ, [1.0]; tstops = Float64[])
        step!(integ)
        @test integ.t == expected
    end
end

@testset "Two successive short CVODE intervals" for alg in (CVODE_BDF(), CVODE_Adams())
    rhs! = (du, u, p, t) -> (du[1] = 0.0; nothing)
    F = ODEFunction{true, SciMLBase.FullSpecialize}
    prob = ODEProblem(F(rhs!; sys = RestartClock()), [1.0], (0.0f0, 1.0f0), [2.0])
    stop = 2.0^-600
    cb = DiscreteCallback((u, t, i) -> t == 1.5 * stop, i -> (i.u[1] += 1.0); save_positions = (false, false))
    integ = init(prob, alg; callback = cb, dtmax = stop, tstops = [stop], dense = false)
    reinit!(integ, [1.0]; t0 = 0.0, tf = 1.5 * stop, tstops = [stop])
    sol = solve!(integ)
    @test successful_retcode(sol)
    @test last(sol.t) == 1.5 * stop
    @test integ.u == [2.0]
end

@testset "CVODE keeps a stop whose squared distance is subnormal" for alg in (CVODE_BDF(), CVODE_Adams())
    rhs! = (du, u, p, t) -> (du[1] = 0.0; nothing)
    stop = 2.0^-537
    hits = Ref(0)
    cb = DiscreteCallback(
        (u, t, i) -> t == stop, i -> (hits[] += 1; i.u[1] += 1.0);
        save_positions = (false, false)
    )
    integ = init(
        ODEProblem(rhs!, [1.0], (0.0, stop)), alg;
        callback = cb, dt = 1.001 * stop, tstops = [stop], dense = false
    )
    sol = solve!(integ)
    @test successful_retcode(sol)
    @test last(sol.t) == stop
    @test hits[] == 1
    @test integ.u == [2.0]

    hits[] = 0
    cb = DiscreteCallback(
        (u, t, i) -> t == stop || t == 1.5 * stop,
        i -> (hits[] += 1; i.u[1] += 1.0);
        save_positions = (false, false)
    )
    integ = init(
        ODEProblem(rhs!, [1.0], (0.0, 1.5 * stop)), alg;
        callback = cb, dtmax = stop, tstops = [stop], dense = false
    )
    sol = solve!(integ)
    @test successful_retcode(sol)
    @test stop in sol.t
    @test last(sol.t) == 1.5 * stop
    @test hits[] == 2
    @test integ.u == [3.0]
end

@testset "CVODE keeps its step history near short stops" for alg in (CVODE_BDF(), CVODE_Adams()), e in (-520, -537)
    s = 2.0^e
    rhs! = (du, u, p, t) -> (du[1] = cos(t / s) / s; nothing)
    tols = (abstol = 1.0e-10, reltol = 1.0e-10)
    for dt in (nothing, s / 1024)
        sol = solve(ODEProblem(rhs!, [0.0], (0.0, s)), alg; dt, tstops = [s], tols...)
        @test successful_retcode(sol)
        @test sol.t[end] == s
        @test abs(sol.u[end][1] - sin(1.0)) < 1.0e-7
        @test sol.stats.naccept < 300
        @test length(sol.t) < 300
    end

    integ = init(ODEProblem(rhs!, [0.0], (0.0, s)), alg; dt = s / 1024, tstops = [s], tols...)
    nsteps = 0
    while integ.t != s && nsteps < 1000
        step!(integ)
        nsteps += 1
    end
    @test integ.t == s
    @test nsteps < 300
    @test abs(integ.u[1] - sin(1.0)) < 1.0e-7

    # Each stop that restarts CVODES must keep counting toward maxiters.
    nstops = 40
    maxiters = 12
    prob = ODEProblem(rhs!, [0.0], (0.0, nstops * s))
    sol = solve(prob, alg; dt = s, dtmax = s, tstops = s .* (1:nstops), maxiters, abstol = 0.1, reltol = 0.1)
    @test sol.retcode == SciMLBase.ReturnCode.MaxIters
    @test 2s < sol.t[end] < nstops * s
    @test sol.stats.naccept + sol.stats.nreject == maxiters
    sol = solve(prob, alg; dt = s, dtmax = s, tstops = s .* (1:nstops), abstol = 0.1, reltol = 0.1)
    @test successful_retcode(sol)
    @test sol.t[end] == nstops * s
    @test sol.stats.naccept + sol.stats.nreject > maxiters
end

@testset "Neighboring CVODE stops preserve the state" for alg in (CVODE_BDF(), CVODE_Adams()), dt in (nothing, 0.25)
    rhs! = (du, u, p, t) -> (du[1] = 2.0^53; nothing)
    F = ODEFunction{true, SciMLBase.FullSpecialize}
    prob = ODEProblem(F(rhs!; sys = RestartClock()), [0.0], (0.5f0, 1.0f0), [2.0])
    stop = nextfloat(0.5)
    b = nextfloat(stop)
    samples = Tuple{Float64, Float64}[]
    cb = DiscreteCallback((u, t, i) -> (push!(samples, (t, u[1])); false), i -> nothing; save_positions = (false, false))
    integ = init(prob, alg; callback = cb, dt, tstops = [stop, b], dense = false, advance_to_tstop = true)
    step!(integ)
    @test integ.t == stop
    @test integ.u[1] ≈ 1
    step!(integ)
    @test last(samples)[1] == b
    @test last(samples)[2] ≈ 2
    @test integ.t == b
    @test integ.u[1] ≈ 2
end
