using Sundials, Test
import SciMLBase
import SymbolicIndexingInterface as SII

struct SaveRecorder
    slots::Vector{Tuple{Union{Nothing, Int}, Float64, Float64, Bool}}
    enabled::Bool
end

SII.symbolic_container(::SaveRecorder) = SII.SymbolCache([:x], [:p], :t)
function SciMLBase.create_parameter_timeseries_collection(sys::SaveRecorder, ps, tspan)
    return sys.enabled && ps[1] >= 0 ? SII.ParameterTimeseriesCollection((), copy(ps)) : nothing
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
    if enabled
        history = SII.get_parameter_timeseries_collection(integ.sol)
        @test SII.parameter_values(history) == [2.0]
        t, times, states = integ.t, copy(integ.sol.t), deepcopy(integ.sol.u)
        integ.p[1] = -1.0
        @test_throws ArgumentError reinit!(integ; t0 = 0.75, tf = 1.0)
        @test (integ.t, integ.sol.t, integ.sol.u) == (t, times, states)
        @test SII.get_parameter_timeseries_collection(integ.sol) === history
        integ.p[1] = 7.0
        reinit!(integ; t0 = 0.75, tf = 1.0, erase_sol = true, reinit_callbacks = false)
        fresh = SII.get_parameter_timeseries_collection(integ.sol)
        @test SII.parameter_values(fresh) == [7.0]
        @test SII.parameter_values(history) == [2.0]
        # A previously inactive clock can also become active at a restart.
        inactive = init(remake(prob; p = [-1.0]), alg)
        inactive.p[1] = 7.0
        @test_throws ArgumentError reinit!(inactive)
    end
end
