using Sundials, Test
import SciMLBase
import ODEProblemLibrary: prob_ode_linear, prob_ode_2Dlinear

prob = prob_ode_linear
dt = 1 // 2^(4)
saveat = float(collect(0:dt:1))
sol = solve(prob, CVODE_BDF())
sol = solve(prob, CVODE_Adams())
@test sol.errors[:l2] < 1.0e-3
sol = solve(prob, CVODE_Adams(); reltol = 1.0e-5)
@test sol.errors[:l2] < 1.0e-5
sol = solve(prob, CVODE_Adams(); reltol = 1.0e-5, abstol = [1.0e-7])
sol = solve(prob, CVODE_Adams(); saveat = saveat)

@test sol.t == saveat

sol = solve(prob, CVODE_Adams(); saveat = dt)

@test sol.t == saveat

sol = solve(prob, CVODE_Adams(); saveat = saveat, save_everystep = true)

@test sol.t != saveat
@test intersect(sol.t, saveat) == saveat

sol = solve(prob, CVODE_Adams(); saveat = saveat, save_everystep = true, save_start = false)

@test sol.t[1] != 0

sol = solve(prob, CVODE_Adams(); tstops = [0.2, 0.5, 0.7])
@test all(t in sol.t for t in [0.2, 0.5, 0.7])

prob = prob_ode_2Dlinear
sol = solve(prob, CVODE_BDF())
sol = solve(prob, CVODE_Adams())
sol = solve(prob, CVODE_Adams(); saveat = saveat)

@test sol.t == saveat

sol = solve(prob, CVODE_Adams(); saveat = [prob.tspan[2]])

@test sol.t == [prob.tspan[2]]

sol = solve(prob, CVODE_Adams(); saveat = saveat, save_everystep = false)

@test sol.t == saveat

for tstops in (0.9, [0.9], (0.9,))
    local sol = solve(prob, CVODE_Adams(); tstops)
    @test 0.9 ∈ sol.t
end

for d_discontinuities in (0.9, [0.9], (0.9,))
    local sol = solve(prob, CVODE_Adams(); d_discontinuities)
    @test 0.9 ∈ sol.t
    local integrator = init(prob, CVODE_Adams(); d_discontinuities)
    reinit!(integrator; tstops = [0.5])
    solve!(integrator)
    @test 0.5 ∈ integrator.sol.t
    @test 0.9 ∈ integrator.sol.t
end

sol = solve(prob, CVODE_Adams())
sol_idxs = solve(prob, CVODE_Adams(); save_idxs = [1], timeseries_errors = false)

@test sol[1, :] == sol_idxs[1, :]

sol_idxs = solve(
    prob, CVODE_Adams(); save_idxs = [1, 2], timeseries_errors = false,
    calculate_error = false
)
@test length(sol_idxs[:, 1]) == 2
@test sol[1, :] == sol_idxs[1, :]
@test sol[2, :] == sol_idxs[2, :]

# Test the other function conversions
k = (du, u, p, t) -> du[1] = u[1]
prob = ODEProblem(k, [1.0], (0.0, 1.0))
sol = solve(prob, CVODE_BDF())
h = (u, p, t) -> u
u0 = [
    1.0 2.0
    3.0 2.0
]
prob = ODEProblem(h, u0, (0.0, 1.0))
sol = solve(prob, CVODE_BDF())

# Test Algorithm Choices
sol1 = solve(prob, CVODE_BDF(; method = :Functional))
sol2 = solve(prob, CVODE_BDF(; linear_solver = :Band, jac_upper = 3, jac_lower = 3))
sol3 = solve(prob, CVODE_BDF(; linear_solver = :Diagonal))
sol4 = solve(prob, CVODE_BDF(; linear_solver = :GMRES))
sol5 = solve(prob, CVODE_BDF(; linear_solver = :FGMRES))
sol6 = solve(prob, CVODE_BDF(; linear_solver = :PCG))
sol7 = solve(prob, CVODE_BDF(; linear_solver = :BCG))
sol8 = solve(prob, CVODE_BDF(; linear_solver = :TFQMR))
sol9 = solve(prob, CVODE_BDF(; linear_solver = :Dense))
# sol12 = solve(prob, CVODE_BDF(; linear_solver = :KLU)) # Requires sparse Jacobian prototype
# Testing LapackDense/LapackBand solvers
sol10 = solve(prob, CVODE_BDF(; linear_solver = :LapackDense))
sol11 = solve(prob, CVODE_BDF(; linear_solver = :LapackBand, jac_upper = 3, jac_lower = 3))

# i686 linear solves can drift slightly past 1e-3 vs the dense reference.
solver_rtol = Sys.WORD_SIZE == 32 ? 2.0e-3 : 1.0e-3
@test isapprox(sol1.u[end], sol2.u[end]; rtol = solver_rtol)
@test isapprox(sol1.u[end], sol3.u[end]; rtol = solver_rtol)
@test isapprox(sol1.u[end], sol4.u[end]; rtol = solver_rtol)
@test isapprox(sol1.u[end], sol5.u[end]; rtol = solver_rtol)
@test isapprox(sol1.u[end], sol6.u[end]; rtol = solver_rtol)
@test isapprox(sol1.u[end], sol7.u[end]; rtol = solver_rtol)
@test isapprox(sol1.u[end], sol8.u[end]; rtol = solver_rtol)
@test isapprox(sol1.u[end], sol9.u[end]; rtol = solver_rtol)
@test isapprox(sol1.u[end], sol10.u[end]; rtol = solver_rtol)
@test isapprox(sol1.u[end], sol11.u[end]; rtol = solver_rtol)

# Test identity preconditioner
global prec_used = false
global psetup_used = false
prec = (z, r, p, t, y, fy, gamma, delta, lr) -> (global prec_used = true; z .= r)
psetup = (
    p, t, u, du, jok, jcurPtr, gamma,
) -> (global psetup_used = true; jcurPtr[] = false)
sol4 = solve(prob, CVODE_BDF(; linear_solver = :GMRES, prec_side = 3, prec = prec))
@test isapprox(sol1.u[end], sol4.u[end]; rtol = 1.0e-3)
@test prec_used
sol4 = solve(
    prob,
    CVODE_BDF(;
        linear_solver = :GMRES, prec_side = 3, prec = prec,
        psetup = psetup
    )
)
@test isapprox(sol1.u[end], sol4.u[end]; rtol = 1.0e-3)
@test psetup_used

# Backwards
prob = deepcopy(prob_ode_2Dlinear)
prob2 = ODEProblem(prob.f, prob.u0, (1.0, 0.0), 1.01)
sol = solve(prob2, CVODE_BDF())
@test maximum(diff(sol.t)) < 0 # Make sure all go negative

number_test(u, p, t) = -u^2 + (p[1] + t + p[2]) * u + p[2]
u0 = 0.0;
tspan = (0.0, 10)
prob = ODEProblem(number_test, u0, tspan, (2.0, 0.01))
sol = solve(prob, CVODE_BDF())

sol = solve(prob2, CVODE_BDF(); maxiters = 1)
@test length(sol.t) == 2

@testset "CVODE restart direction" begin
    function unit_rate!(du, u, p, t)
        du[1] = 1.0
        return nothing
    end

    prob = ODEProblem(unit_rate!, [0.0], (0.0, 1.0))
    for alg in (CVODE_BDF(), CVODE_Adams())
        @testset "$(typeof(alg))" begin
            integrator = init(prob, alg; dense = false, abstol = 1.0e-8, reltol = 1.0e-8)
            solve!(integrator)
            for (t0, tf) in ((1.0, 0.0), (0.0, 1.0))
                reinit!(integrator, [t0]; t0, tf, tstops = [0.5])
                sol = solve!(integrator)
                @test SciMLBase.successful_retcode(sol)
                @test 0.5 in sol.t
                @test sol.t[end] == tf
                @test isapprox(sol.u[end][1], tf; atol = 1.0e-8)
            end
        end
    end
end

@testset "CVODE AutoSpecialize with Float32 time" begin
    rhs!(du, u, p, t) = (du[1] = -u[1]; nothing)
    @testset "$alg, $T" for alg in (CVODE_BDF(), CVODE_Adams()), T in (Float32, Float64)
        for S in (Sundials.SciMLBase.FullSpecialize, Sundials.SciMLBase.AutoSpecialize)
            f = ODEFunction{true, S}(rhs!)
            prob = ODEProblem(f, [1.0], (zero(T), T(0.5)), [2.0])
            sol = solve(prob, alg; reltol = 1.0e-8, abstol = 1.0e-10)
            @test successful_retcode(sol)
            @test sol.u[end][1] ≈ exp(-0.5) rtol = 1.0e-6
        end
    end
end

@testset "CVODE zero-width restart continuation" begin
    unit_rate!(du, u, p, t) = (du[1] = 1.0; nothing)
    for alg in (CVODE_BDF(), CVODE_Adams()), start in (0.0, 2.0)
        prob = ODEProblem(unit_rate!, [start], (start, 1.0))
        integrator = init(prob, alg; dense = false, abstol = 1.0e-8, reltol = 1.0e-8)
        solve!(integrator)
        reinit!(integrator, [1.0]; t0 = 1.0, tf = 1.0)
        sol = solve!(integrator)
        @test SciMLBase.successful_retcode(sol)
        @test sol.t[end] == 1.0
        @test sol.u[end][1] ≈ 1.0 atol = 1.0e-8
        target = 2.0 - start
        add_tstop!(integrator, target)
        sol = solve!(integrator)
        @test SciMLBase.successful_retcode(sol)
        @test sol.t[end] == target
        @test sol.u[end][1] ≈ target atol = 1.0e-8

        reinit!(integrator, [1.0]; t0 = 1.0, tf = target)
        sol = solve!(integrator)
        @test SciMLBase.successful_retcode(sol)
        @test sol.t[end] == target
        @test sol.u[end][1] ≈ target atol = 1.0e-8
    end
end

# https://github.com/SciML/Sundials.jl/issues/622
@testset "scalar save_idxs without the initial save" begin
    for alg in (CVODE_BDF(), CVODE_Adams(), ARKODE(), ARKODE(Sundials.Explicit())),
            idx in (1, 2, [1], [2])

        prob = ODEProblem((du, u, p, t) -> fill!(du, 2.0), [1.0, 3.0], (0.0, 1.0))
        sol = solve(prob, alg; save_idxs = idx, save_start = false, save_everystep = false)
        @test sol.t == [1.0]
        @test only(sol.u) ≈ [3.0, 5.0][idx]
    end
end

@testset "save_idxs at the endpoint, dense and saveat" begin
    for alg in (CVODE_BDF(), CVODE_Adams(), ARKODE(), ARKODE(Sundials.Explicit())),
            idx in (2, [2])

        prob = ODEProblem(
            (du, u, p, t) -> (du[1] = 2.0; du[2] = -1.0), [1.0, 3.0], (0.0, 1.0)
        )
        sol = solve(
            prob, alg; save_idxs = idx, save_start = false, save_everystep = false,
            dense = true
        )
        @test sol.t == [1.0]
        @test only(sol.u) ≈ [3.0, 2.0][idx]
        @test only(sol.interp.du) ≈ [2.0, -1.0][idx]

        sol = solve(
            prob, alg; save_idxs = idx, save_start = false, saveat = [0.5], save_end = true
        )
        @test sol.t == [0.5, 1.0]
        @test sol.u ≈ [[2.0, 2.5][idx], [3.0, 2.0][idx]]

        sol = solve(prob, alg; save_idxs = idx, save_everystep = false)
        @test sol.t == [0.0, 1.0]
        @test sol.u[1] ≈ [1.0, 3.0][idx]
        @test sol.u[end] ≈ [3.0, 2.0][idx]
    end
end

@testset "scalar ODE state with a collection save_idxs" begin
    for alg in (CVODE_BDF(), CVODE_Adams(), ARKODE(), ARKODE(Sundials.Explicit()))
        prob = ODEProblem((u, p, t) -> 2.0, 1.0, (0.0, 1.0))

        # Without the initial save the storage holds the projected scalar values.
        sol = solve(prob, alg; save_idxs = [1], save_start = false, saveat = [0.5, 1.0])
        @test sol.t == [0.5, 1.0]
        @test sol.u ≈ [2.0, 3.0]
        @test SciMLBase.successful_retcode(sol)

        # With the initial save the storage holds the one-element collections;
        # the initial, scheduled and endpoint saves must all write into it.
        sol = solve(
            prob, alg; save_idxs = [1], save_start = true, save_everystep = false,
            dense = true
        )
        @test SciMLBase.successful_retcode(sol)
        @test sol.t == [0.0, 1.0]
        @test sol.u ≈ [[1.0], [3.0]]
        @test sol.interp.du ≈ [[2.0], [2.0]]

        sol = solve(
            prob, alg; save_idxs = [1], save_start = true, saveat = [0.5], save_end = true
        )
        @test SciMLBase.successful_retcode(sol)
        @test sol.t == [0.0, 0.5, 1.0]
        @test sol.u ≈ [[1.0], [2.0], [3.0]]

        # An integer selector keeps the scalar representation.
        sol = solve(prob, alg; save_idxs = 1, save_start = true, save_everystep = false)
        @test SciMLBase.successful_retcode(sol)
        @test sol.t == [0.0, 1.0]
        @test sol.u ≈ [1.0, 3.0]
    end
end
