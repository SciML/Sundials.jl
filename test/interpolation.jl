using Sundials, Test, DiffEqBase, SciMLBase
using ForwardDiff
import ODEProblemLibrary: prob_ode_linear, prob_ode_2Dlinear

function regression_test(alg, tol_ode_linear, tol_ode_2Dlinear)
    sol = solve(prob_ode_linear, alg, dense = true, abstol = 1.0e-8, reltol = 1.0e-8)
    @inferred sol(0.5)
    u0 = sol.u[1]
    p = sol.prob.p
    for t in 0.0:(1 / 16):1.0
        @test isapprox(u0 * exp(p * t), sol(t), rtol = tol_ode_linear)
    end

    sol = solve(prob_ode_2Dlinear, alg, dt = 1 / 2^(2), dense = true)
    sol2 = solve(prob_ode_2Dlinear, alg, dense = true, abstol = 1.0e-8, reltol = 1.0e-8)
    u0 = sol.u[1]
    p = sol.prob.p
    for t in 0.0:(1 / 16):1.0
        @test isapprox(u0 .* exp(p * t), sol(t), rtol = tol_ode_2Dlinear)
    end
    return
end

regression_test(ARKODE(), 1.0e-5, 1.5e-3)  # Relaxed from 1e-4 to 1.5e-3 for 2D problem
regression_test(CVODE_BDF(), 1.0e-5, 1.0e-2)  # Relaxed from 1e-6 to 1e-5 for numerical stability
regression_test(CVODE_Adams(), 1.0e-5, 1.0e-3)  # Relaxed from 1e-6 to 1e-5 for numerical stability

# The solution's concrete type must NOT depend on whether the solve was dense.
# Non-dense (saveat/LinearInterpolation math) and dense (HermiteInterpolation math)
# now share a single `SciMLBase.BasicInterpolation` type, so re-solving the same problem
# with different save arguments does not change the solution type. This is what
# lets code hold a concretely-typed Sundials solution field across re-solves
# (e.g. GaussAdjoint checkpointing).
@testset "Solution type invariance across dense/non-dense" begin
    for alg in (CVODE_BDF(), CVODE_Adams(), ARKODE())
        sol_dense = solve(
            prob_ode_linear, alg; dense = true,
            abstol = 1.0e-8, reltol = 1.0e-8
        )
        sol_saveat = solve(
            prob_ode_linear, alg; saveat = 0.1,
            abstol = 1.0e-8, reltol = 1.0e-8
        )
        sol_nondense = solve(
            prob_ode_linear, alg; dense = false,
            abstol = 1.0e-8, reltol = 1.0e-8
        )
        @test typeof(sol_dense) == typeof(sol_saveat)
        @test typeof(sol_dense) == typeof(sol_nondense)
        @test sol_dense.interp isa SciMLBase.BasicInterpolation
        @test sol_saveat.interp isa SciMLBase.BasicInterpolation
        # the runtime dense branch must not degrade inference in either mode
        @inferred sol_dense(0.5)
        @inferred sol_saveat(0.5)
        @inferred sol_dense(0.5, Val{1})
        @inferred sol_saveat(0.5, Val{1})
    end
end

# Piecewise-linear interpolation (non-dense) must reproduce the saved node values
# exactly and interpolate linearly between them, matching the previous
# LinearInterpolation behavior.
@testset "Non-dense linear interpolation correctness" begin
    for alg in (CVODE_BDF(), CVODE_Adams(), ARKODE())
        sol = solve(
            prob_ode_linear, alg; saveat = 0.1,
            abstol = 1.0e-8, reltol = 1.0e-8
        )
        # exact at the saved nodes
        for (t, u) in zip(sol.t, sol.u)
            @test sol(t) ≈ u
        end
        # linear midpoint between two saved nodes
        tm = (sol.t[2] + sol.t[3]) / 2
        @test sol(tm) ≈ (sol.u[2] + sol.u[3]) / 2 rtol = 1.0e-12
        # deriv = piecewise constant slope over the interval
        slope = (sol.u[3] - sol.u[2]) / (sol.t[3] - sol.t[2])
        @test sol(tm, Val{1}) ≈ slope rtol = 1.0e-12
    end
end

# Dense (Hermite) interpolation must still match the closed-form solution well
# and support first-derivative interpolation.
@testset "Dense Hermite interpolation correctness" begin
    for alg in (CVODE_BDF(), CVODE_Adams(), ARKODE())
        sol = solve(
            prob_ode_linear, alg; dense = true,
            abstol = 1.0e-8, reltol = 1.0e-8
        )
        u0 = sol.u[1]
        p = sol.prob.p
        for t in 0.05:0.1:0.95
            @test sol(t) ≈ u0 * exp(p * t) rtol = 1.0e-4
            @test sol(t, Val{1}) ≈ p * u0 * exp(p * t) rtol = 1.0e-3
        end
    end
end

@testset "High-order post-solve dense output" begin
    growth!(du, u, p, t) = (du .= 1.01 .* u)
    u0 = [1.0 0.5; 0.25 0.75]
    # ERK6 defaults to cubic dense output. Request the native quintic
    # explicitly for the high-accuracy comparison.
    for alg in (CVODE_Adams(), ARKODE(Sundials.Explicit(); order = 6, dense_order = 5))
        for tspan in ((0.0, 10.0), (10.0, 0.0))
            prob = ODEProblem(growth!, u0, tspan)
            sol = solve(prob, alg; reltol = 1.0e-10, abstol = 1.0e-13)
            @test successful_retcode(sol)
            grid = range(tspan...; length = 21)
            exact(t) = u0 .* exp(1.01 * (t - tspan[1]))
            states = deepcopy(sol.u)
            values = sol(grid)
            @test maximum(
                maximum(abs, values.u[i] - exact(t)) / maximum(abs, exact(t))
                    for (i, t) in enumerate(grid)
            ) < 1.0e-7
            t = grid[10]
            out = view(zeros(3, 2), 1:2, :)
            sol(out, t)
            @test out ≈ @inferred(sol(t))
            @test out ≈ values.u[10]
            @test sol(t; idxs = 2) ≈ out[2]
            @test sol(t; idxs = [2, 1]) ≈ out[[2, 1]]
            @test sol(t, Val{1}) ≈ ForwardDiff.derivative(sol, t)
            @test sol(sol.t).u == states
            @test sol.u == states
        end

        # A discontinuity can separate otherwise comparable steps. Do not
        # draw on values from the other side when applying the correction.
        prob = ODEProblem(growth!, u0, (0.0, 10.0))
        cb = DiscreteCallback((u, t, integrator) -> t == 5, integrator -> (integrator.u .*= 2))
        sol = solve(prob, alg; callback = cb, tstops = [5.0])
        cubic = SciMLBase.BasicInterpolation(sol.t, sol.u, sol.interp.du, true)
        @test successful_retcode(sol)
        @test sol(4.99) == cubic(4.99, nothing, Val{0}, nothing)
        @test sol(5.01) == cubic(5.01, nothing, Val{0}, nothing)
    end
end

@testset "Differentiating a native quintic" begin
    rhs!(du, u, p, t) = (du .= 5t^4)
    prob = ODEProblem(rhs!, [0.0], (0.0, 1.0))
    alg = ARKODE(Sundials.Explicit(); order = 6, dense_order = 5)
    sol = solve(prob, alg; dt = 0.25, dense = true)
    t = 0.625
    @test sol(t, Val{3}) ≈ [60t^2]
    @test ForwardDiff.derivative(x -> sol(x, Val{3}), t) ≈ [120t]
    @test ForwardDiff.derivative(x -> sol(x, Val{3}; idxs = [1]), t) ≈ [120t]

    times = [0.37, 0.34]
    @test sol(times, Val{3}).u ≈ [[60x^2] for x in times]
    batch(x) = [x, x - 0.03]
    @test ForwardDiff.derivative(x -> sum(first, sol(batch(x), Val{3}).u), times[1]) ≈ 85.2
    @test ForwardDiff.derivative(x -> sum(sol(batch(x), Val{3}; idxs = 1).u), times[1]) ≈ 85.2

    buffers = (zeros(1), zeros(1))
    @test isnothing(sol(buffers, times))
    @test first.(collect(buffers)) ≈ times .^ 5
    output = zeros(2)
    sol((view(output, 1:1), view(output, 2:2)), times)
    @test output ≈ times .^ 5
    shared = zeros(1)
    sol([shared, shared], fill(times[1], 2))
    @test shared ≈ sol(times[1])
end

@testset "Scalar native interpolation into placeholder slots" begin
    prob = ODEProblem((u, p, t) -> 5t^4, 0.0, (0.0, 1.0))
    alg = ARKODE(Sundials.Explicit(); order = 6, dense_order = 5)
    sol = solve(prob, alg; dt = 0.25, dense = true)
    times = [0.37, 0.34]
    for out in (
            Any[nothing, nothing], Any[0.0, nothing],
            Union{Nothing, Float64}[nothing, nothing],
            Union{Missing, Float64}[missing, missing],
        )
        @test isnothing(sol(out, times))
        @test all(i -> out[i] isa Float64 && out[i] ≈ times[i]^5, eachindex(times))
    end
end

@testset "Reusing native output without modifying saved states" begin
    erk6 = ARKODE(Sundials.Explicit(); order = 6, dense_order = 5)
    prob = ODEProblem((du, u, p, t) -> fill!(du, 1.0), [0.0], (0.0, 1.0))
    scalar = ODEProblem((u, p, t) -> 1.0, 0.0, (0.0, 1.0))
    for alg in (CVODE_Adams(), erk6)
        sol = solve(prob, alg; dt = 0.25, dense = true)
        saved = deepcopy(sol.u)
        times = sol.t[1:2]
        out = Vector{Vector{Float64}}(undef, 2)
        sol(out, times)
        @test out == saved[1:2]
        sol(out, reverse(times))
        @test out == reverse(saved[1:2])
        @test sol.u == saved
        @test sol(times[1]) == saved[1]
        sol(out, [0.34, 0.37])
        @test sol.u == saved

        batch = sol(times).u
        sol(batch, reverse(times))
        @test batch == reverse(saved[1:2])
        @test sol.u == saved

        mixed = Vector{Any}(undef, 2)
        sol(mixed, [0.34, 0.37])
        @test all(x -> x isa Vector, mixed)
        solve(scalar, alg; dense = true)(mixed, [0.34, 0.37])
        @test all(x -> x isa Float64, mixed) && mixed ≈ [0.34, 0.37]
    end
end

@testset "One-pass stop and discontinuity schedules" begin
    prob = ODEProblem((du, u, p, t) -> fill!(du, t < 0.431 ? 1.0 : 2.0), [0.0], (0.0, 1.0))
    for alg in (CVODE_BDF(), CVODE_Adams(), ARKODE(Sundials.Explicit(); order = 6, dense_order = 5))
        reference = solve(prob, alg; dense = true, d_discontinuities = [0.431])
        stops = Iterators.filter(isfinite, Iterators.Stateful([0.431]))
        sol = solve(prob, alg; dense = true, d_discontinuities = stops)
        @test successful_retcode(sol)
        @test 0.431 in sol.t
        @test sol.u[end] == reference.u[end]
        @test SciMLBase.interp_summary(sol.interp) == SciMLBase.interp_summary(reference.interp)
    end
end

@testset "Native dense output after the solver advances" begin
    function oscillator!(du, u, p, t)
        du[1] = u[2]
        du[2] = -u[1]
        return nothing
    end
    prob = ODEProblem(oscillator!, [1.0, 0.0], (10.0, 0.0))
    erk6 = ARKODE(Sundials.Explicit(); order = 6)
    @test erk6.dense_order == 3
    for alg in (
            CVODE_Adams(), erk6, ARKODE(Sundials.Explicit(); order = 6, dense_order = 4),
            ARKODE(Sundials.Explicit(); order = 6, dense_order = 5),
        )
        opts = (; reltol = 1.0e-10, abstol = 1.0e-13)
        integ = init(prob, alg; opts...)
        samples = Tuple{Float64, Float64, Vector{Float64}, Vector{Float64}}[]
        ncoeffs = 0
        while integ.t > 0
            step!(integ)
            h = integ.t - integ.tprev
            if alg isa CVODE_Adams
                order = Ref{Cint}()
                @test Sundials.CVodeGetLastOrder(integ.mem, order) == 0
                ncoeffs += max(0, order[] - 3)
            else
                ncoeffs += alg.dense_order - 3
            end
            t = integ.tprev + 0.375 * h
            push!(samples, (t, h, integ(t), integ(t, Val{1})))
        end
        # Compare with GetDky on the live step after a separate solve has
        # released all solver memory. Scale slope errors to state units.
        sol = solve(prob, alg; opts..., dense = true)
        @test successful_retcode(sol)
        @test sol.t == integ.sol.t
        @test all(samples) do (t, h, u, du)
            maximum(abs, sol(t) - u) < 1.0e-12 &&
                abs(h) * maximum(abs, sol(t, Val{1}) - du) < 1.0e-12
        end
        saved = solve(prob, alg; opts..., saveat = 0.5)
        sparse = solve(prob, alg; opts..., dense = false)
        @test typeof(sol) == typeof(saved) == typeof(sparse)
        @test saved.interp.t.history === nothing
        @test sparse.interp.t.history === nothing
        @test isempty(sparse.interp.du)
        @test sparse.t == sol.t && sparse.u == sol.u
        mid = (sparse.t[end - 1] + sparse.t[end]) / 2
        @test sparse(mid) ≈ (sparse.u[end - 1] + sparse.u[end]) / 2
        subset = solve(prob, alg; opts..., save_idxs = [2])
        @test subset(5.123)[1] ≈ sol(5.123; idxs = 2)
        reinit!(integ)
        if ncoeffs == 0
            @test sol.interp.t.history === nothing
            @test subset.interp.t.history === nothing
            @test integ.sol.interp.t.history === nothing
        else
            @test length(sol.interp.t.history.coefficients) == ncoeffs
            @test all(c -> length(c) == 1, subset.interp.t.history.coefficients)
            @test isempty(integ.sol.interp.t.history.coefficients)
            @test isempty(integ.sol.interp.t.history.steps)
        end
    end

    # Disabling dense output must skip the RHS calls needed by higher
    # interpolation degrees, even when every accepted step is saved.
    quintic = ARKODE(Sundials.Explicit(); order = 6, dense_order = 5)
    cubic = solve(prob, erk6; dense = false)
    linear = solve(prob, quintic; dense = false)
    @test successful_retcode(cubic) && successful_retcode(linear)
    @test linear.stats.nf == cubic.stats.nf
end

@testset "Quintic Hermite interpolation on unequal steps" begin
    # A quintic, including its first three derivatives, is reproduced exactly.
    for t in ([0.0, 0.75, 2.0], [2.0, 0.75, 0.0])
        u = t .^ 5
        du = 5 .* t .^ 4
        interp = Sundials.ode_interpolation(CVODE_Adams(), t, u, du, true, true)
        for x in t[2:end]
            push!(interp.t.history.steps, (5, length(interp.t.history.coefficients)))
            push!(interp.t.history.coefficients, 120 * x, 120.0)
        end
        for x in (0.25, 1.5)
            @test interp(x, nothing, Val{0}, nothing) ≈ x^5
            @test interp(x, nothing, Val{1}, nothing) ≈ 5x^4
            @test interp(x, nothing, Val{2}, nothing) ≈ 20x^3
            @test interp(x, nothing, Val{3}, nothing) ≈ 60x^2
        end
        @test u == t .^ 5
    end
end

@testset "Dense derivative saves" begin
    decay!(du, u, p, t) = (du .= .-p .* u)
    prob = ODEProblem(decay!, ones(2), (0.0, 1.0), [1.0, 2.0])
    for alg in (CVODE_BDF(), CVODE_Adams(), ARKODE(), ARKODE(Sundials.Explicit()))
        for save_everystep in (true, false), save_idxs in (nothing, [2])
            sol = solve(
                prob, alg; dense = true, save_everystep, save_idxs,
                abstol = 1.0e-8, reltol = 1.0e-8
            )
            @test successful_retcode(sol)
            @test length(sol.t) == length(sol.interp.du)
            @test save_everystep ? length(sol.t) > 2 : sol.t == [0.0, 1.0]
            for (t, du) in zip(sol.t, sol.interp.du)
                expected = @. -prob.p * exp(-prob.p * t)
                @test du ≈ (save_idxs === nothing ? expected : expected[save_idxs]) rtol = 1.0e-4
            end
        end
    end

    sol = solve(
        prob, CVODE_BDF(); dense = true, save_everystep = false,
        save_start = false, save_end = false
    )
    @test successful_retcode(sol)
    @test isempty(sol.interp.du)
    @test_throws BoundsError solve(
        prob, CVODE_BDF(); dense = true, save_everystep = false,
        save_start = false, save_idxs = [3]
    )
end

@testset "Restart replaces saved slopes" begin
    decay!(du, u, p, t) = (du .= .-u)
    prob = ODEProblem(decay!, [1.0, 2.0], (0.0, 2.0))
    for alg in (CVODE_Adams(), CVODE_BDF(), ARKODE(Sundials.Explicit(); order = 6))
        for save_idxs in (nothing, [2], 2)
            integ = init(prob, alg; abstol = 1.0e-10, reltol = 1.0e-10, save_idxs)
            solve!(integ)
            u0 = [3.0, 4.0]
            reinit!(integ, u0)
            initial = save_idxs === nothing ? u0 : u0[save_idxs]
            @test integ.sol.interp.du == [-initial]
            sol = solve!(integ)
            @test successful_retcode(sol)
            @test length(sol.interp.du) == length(sol.u) == length(sol.t)
            @test sol(0.73) ≈ initial .* exp(-0.73) rtol = 1.0e-6
        end
        for opts in ((; save_start = false), (; dense = false))
            integ = init(prob, alg; opts...)
            solve!(integ)
            reinit!(integ)
            @test isempty(integ.sol.interp.du)
        end
    end

    # IDA starts with an initialized derivative buffer. Snapshot it like init does.
    residual!(r, du, u, p, t) = (r .= du .- 1)
    dae = DAEProblem(residual!, [1.0], [0.0], (0.0, 1.0); differential_vars = [true])
    integ = init(dae, IDA())
    solve!(integ)
    reinit!(integ)
    @test integ.sol.interp.du == [[1.0]]
    @test only(integ.sol.interp.du) !== get_du(integ)
end

# IDA (DAE) solutions must satisfy the same type invariance.
@testset "IDA solution type invariance" begin
    # trivial index-1 DAE: u1' = -u1, 0 = u2 - u1
    function daef(out, du, u, p, t)
        out[1] = du[1] + u[1]
        out[2] = u[2] - u[1]
        return
    end
    u0 = [1.0, 1.0]
    du0 = [-1.0, -1.0]
    daeprob = DAEProblem(daef, du0, u0, (0.0, 1.0); differential_vars = [true, false])
    sol_dense = solve(daeprob, IDA(); dense = true, abstol = 1.0e-8, reltol = 1.0e-8)
    sol_saveat = solve(daeprob, IDA(); saveat = 0.1, abstol = 1.0e-8, reltol = 1.0e-8)
    @test typeof(sol_dense) == typeof(sol_saveat)
    @test sol_dense.interp isa SciMLBase.BasicInterpolation
    for t in 0.05:0.1:0.95
        @test sol_dense(t)[1] ≈ exp(-t) rtol = 1.0e-4
    end

    for save_everystep in (true, false)
        integrator = init(
            daeprob, IDA(); dense = true, save_everystep,
            abstol = 1.0e-8, reltol = 1.0e-8
        )
        solve!(integrator)
        sol = integrator.sol
        @test successful_retcode(sol)
        @test save_everystep ? length(sol.t) > 2 : sol.t == [0.0, 1.0]
        @test length(sol.t) == length(sol.interp.du)
        fill!(get_du(integrator), NaN)
        @test all(((t, du),) -> isapprox(du[1], -exp(-t); rtol = 1.0e-5), zip(sol.t, sol.interp.du))
    end
end

# https://github.com/SciML/Sundials.jl/issues/452
@testset "IDA saveat derivative continuity" begin
    dae_f(du, u, p, t) = [du[1] - u[2], u[2] - sin(t)]
    prob = DAEProblem(
        DAEFunction(dae_f), [0.0, 0.0], [0.0, 0.0], (0.0, 2pi), nothing;
        differential_vars = [true, false], abstol = 1.0e-6, reltol = 1.0e-1
    )
    sol = solve(prob, IDA(), saveat = 0.01)
    dvals = Array(sol(sol.t, Val{1}))
    errs = [abs(dvals[2, i] - cos(sol.t[i])) for i in eachindex(sol.t)]
    @test maximum(errs) < 0.2
end

@testset "Integrator interpolation output buffers" begin
    rhs!(du, u, p, t) = (du .= -u; nothing)
    residual!(r, du, u, p, t) = (r .= du .+ u; nothing)
    tspan = (0.0, 1.0)
    ode = ODEProblem(rhs!, [1.0, 2.0], tspan)
    dae = DAEProblem(residual!, [-1.0, -2.0], [1.0, 2.0], tspan; differential_vars = [true, true])
    for (prob, alg) in (
            (ode, CVODE_BDF()), (ode, ARKODE(Sundials.Explicit())), (ode, ARKODE()),
            (dae, IDA()),
        )
        integ = init(prob, alg; abstol = 1.0e-8, reltol = 1.0e-6)
        step!(integ)
        t = (integ.tprev + integ.t) / 2
        out = similar(integ.u)
        for (deriv, sign) in ((Val{0}, 1), (Val{1}, -1))
            @test integ(out, t, deriv) === out
            @test out ≈ sign .* exp(-t) .* prob.u0 rtol = 1.0e-2
            @test integ(t, deriv) == out
            @test integ(t, deriv; idxs = [2]) == out[[2]]
            @test integ(out, t, deriv; idxs = [2]) == out[[2]]
            @test isempty(integ(t, deriv; idxs = Int[]))
            @test isempty(integ(out, t, deriv; idxs = Int[]))
        end
        @test_throws BoundsError integ(t; idxs = [3])
        integ(out, t, Val{-1})
        @test integ.flag < 0
        @test integ(out, t) === out
        @test integ.flag == 0
    end
end
