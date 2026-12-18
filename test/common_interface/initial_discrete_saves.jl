using Sundials, Test
import SciMLBase
import SymbolicIndexingInterface as SII

struct InitialDiscreteSys
    cache::SII.SymbolCache
end
SII.symbolic_container(sys::InitialDiscreteSys) = sys.cache
function SciMLBase.create_parameter_timeseries_collection(::InitialDiscreteSys, p, tspan)
    series = SciMLBase.DiffEqArray(Vector{Float64}[], Float64[])
    return SII.ParameterTimeseriesCollection((series,), deepcopy(p))
end
SciMLBase.get_saveable_values(::InitialDiscreteSys, p::Vector{Float64}, idx) = [p[1]]

@testset "Initial discrete parameter saves" begin
    cache = SII.SymbolCache(
        [:x], Dict(:p => 1), :t;
        timeseries_parameters = Dict(:p => SII.ParameterTimeseriesIndex(1, 1))
    )
    f = ODEFunction((du, u, p, t) -> (du[1] = 0.0; nothing); sys = InitialDiscreteSys(cache))
    prob = ODEProblem(f, [1.0], (0.0, 1.0), [1.0])
    for alg in (CVODE_BDF(), CVODE_Adams()), enabled in (true, false)
        cb = DiscreteCallback(
            (u, t, integrator) -> false, integrator -> nothing;
            saved_clock_partitions = (1,), initialize_save_discretes = enabled
        )
        integrator = init(prob, alg; callback = cb)
        expected = enabled ? [1.0] : Float64[]
        @test integrator.sol.ps[:p] == expected
        @test integrator.sol.discretes.collection[1].t == (enabled ? [0.0] : Float64[])
        sol = solve!(integrator)
        @test successful_retcode(sol)
        @test sol.ps[:p] == expected
    end
    for alg in (CVODE_BDF(), CVODE_Adams())
        cb = DiscreteCallback(
            (u, t, integrator) -> false, integrator -> nothing;
            saved_clock_partitions = (1,),
            initialize = (cb, u, t, integrator) -> SciMLBase.save_discretes!(integrator, 1)
        )
        integrator = init(prob, alg; callback = cb)
        @test integrator.sol.ps[:p] == [1.0]
        @test integrator.sol.discretes.collection[1].t == [0.0]
    end
end
