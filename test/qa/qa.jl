using SciMLTesting, Sundials, Test
using JET, AllocCheck

# The SciML common interface Sundials deliberately reexports so that `using Sundials`
# is enough to build and solve a problem. Owned and documented upstream; kept in sync
# with the reexport `export` block in src/Sundials.jl.
const REEXPORTS = (
    :BrownFullBasicInit, :CallbackSet, :CheckInit, :ContinuousCallback, :DAEFunction,
    :DAEProblem, :DAESolution, :DECallback, :DEIntegrator, :DEStats,
    :DefaultInit, :DiscreteCallback, :EnsembleAnalysis,
    :EnsembleDistributed, :EnsembleProblem, :EnsembleSerial, :EnsembleSolution,
    :EnsembleSplitThreads, :EnsembleSummary, :EnsembleThreads, :NoInit,
    :NonlinearFunction, :NonlinearProblem, :NonlinearSolution, :NullParameters,
    :ODEFunction, :ODEProblem, :ODESolution, :OverrideInit, :ReturnCode,
    :ShampineCollocationInit, :SplitFunction, :SplitODEProblem, :SteadyStateProblem,
    :SteadyStateSolution, :VectorContinuousCallback, :add_saveat!, :add_tstop!,
    :addsteps!, :change_t_via_interpolation!, :check_error, :check_error!, :get_du,
    :get_du!, :get_tmp_cache, :init, :last_step_failed,
    :reeval_internals_due_to_modification!, :reinit!, :remake, :savevalues!,
    :set_proposed_dt!, :solve, :solve!, :step!, :successful_retcode, :terminate!,
    :u_modified!,
)

run_qa(Sundials; reexports_allow = REEXPORTS)

@testset "Reexport surface" begin
    # Every approved reexport must actually be reachable from `using Sundials`, so the
    # allow-list cannot drift into approving names the package no longer provides.
    # `isdefined(@__MODULE__, ...)` tests the property directly: this file's `using
    # Sundials` is what has to bring the name into scope.
    @testset "$name" for name in REEXPORTS
        @test name in names(Sundials)
        @test isdefined(@__MODULE__, name)
    end
end

@testset "JET static analysis" begin
    @testset "Algorithm constructors" begin
        for C in (
                Sundials.CVODE_BDF, Sundials.CVODE_Adams, Sundials.IDA,
                Sundials.ARKODE, Sundials.KINSOL,
            )
            rep = JET.report_call(C, ())
            @test length(JET.get_reports(rep)) == 0
        end
    end

    @testset "Restart saveat heaps" begin
        rhs!(du, u, p, t) = fill!(du, 0)
        opts = init(ODEProblem(rhs!, [1.0], (0.0, 1.0)), CVODE_BDF()).opts
        JET.@test_opt target_modules = (Sundials,) Sundials.rebuild_restart_heaps!(
            opts, Float64[], Float64[], 0.0:0.25:1.0, 1.0, (0.0, 1.0), Float64
        )
    end

    @testset "Dense derivative save" begin
        prob = ODEProblem((du, u, p, t) -> (du .= .-u), [1.0], (0.0, 1.0))
        integrator = init(prob, CVODE_BDF())
        JET.@test_opt target_modules = (Sundials,) Sundials.save_derivative!(integrator, Vector{Float64})
    end

    @testset "Scoped interpolation N_Vector" begin
        out = zeros(2)
        ctx = Sundials.ContextHandle()
        JET.@test_opt target_modules = (Sundials,) Sundials.with_interpolation_nvector(_ -> nothing, out, ctx)
    end
end

@testset "In-place quintic correction" begin
    t = [0.0, 0.75, 2.0]
    u = [[x^5] for x in t]
    du = [[5x^4] for x in t]
    id = Sundials.ode_interpolation(CVODE_Adams(), t, u, du, true, true)
    push!(id.t.history.steps, (5, 0))
    push!(id.t.history.coefficients, [90.0], [120.0])
    out = zeros(1)
    JET.@test_opt target_modules = (Sundials,) Sundials.add_correction!(
        out, id, 0.25, nothing, Val(0), true
    )
    @test isempty(
        AllocCheck.check_allocs(
            Sundials.add_correction!,
            (typeof(out), typeof(id), Float64, Nothing, Val{0}, Bool)
        )
    )
end
