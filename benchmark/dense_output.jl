# Run with julia --project benchmark/dense_output.jl in each checkout.
# Use the same script and dependencies when comparing revisions.
using Sundials, SciMLBase, Random, Statistics

function growth!(du, u, p, t)
    @inbounds for i in eachindex(u)
        du[i] = 1.01 * u[i]
    end
    return nothing
end

function measure(f, n)
    f() # compile before measuring
    GC.gc()
    samples = map(1:15) do _
        r = @timed for _ in 1:n
            f()
        end
        (1.0e6 * r.time / n, r.bytes / n)
    end
    return median(first.(samples)), median(last.(samples))
end

function benchmark_dense(u0, name, alg; kwargs...)
    prob = ODEProblem(ODEFunction{true, SciMLBase.FullSpecialize}(growth!), u0, (0.0, 10.0))
    simulate() = solve(prob, alg; abstol = 1.0e-13, reltol = 1.0e-10, kwargs...)
    sol = simulate()
    @assert successful_retcode(sol)
    grid = range(0.0, 10.0; length = 21)
    function err(t)
        exact = u0 .* exp(1.01 * t)
        return maximum(abs, sol(t) - exact) / maximum(abs, exact)
    end
    # Count shared solution and interpolant storage only once.
    retained = Base.summarysize((sol.t, sol.u, sol.interp))
    t = (sol.t[end - 4] + sol.t[end - 5]) / 2
    out = similar(u0)
    large = length(u0) > 100
    solve_stats = measure(simulate, large ? 1 : 50)
    query_stats = measure(() -> sol(out, t), large ? 120 : 10000)
    grid_stats = measure(() -> sol(grid), large ? 4 : 300)
    total_stats = measure(() -> simulate()(grid), large ? 1 : 50)
    row = (
        name, length(u0), length(sol.t) - 1, sol.stats.nreject, sol.stats.nf,
        err(10.0), maximum(err, grid), maximum(err, range(0.0, 10.0; length = 1003)),
        retained, solve_stats..., query_stats..., grid_stats..., total_stats...,
    )
    return println(join(row, ','))
end

println(
    "case,n,intervals,reject,nf,endpoint,err21,err1003,retained_B,solve_us,solve_B," *
        "query_us,query_B,grid_us,grid_B,total_us,total_B"
)
Random.seed!(123)
for u0 in (rand(100, 100), [1.0, 2.0])
    benchmark_dense(u0, "Adams", CVODE_Adams())
    # High-accuracy configuration and the native cubic default as a control.
    quintic = ARKODE(Sundials.Explicit(); order = 6, dense_order = 5)
    benchmark_dense(u0, "ERK6d5", quintic; dense = true)
    benchmark_dense(u0, "ERK6", ARKODE(Sundials.Explicit(); order = 6))
    if length(u0) > 100
        benchmark_dense(u0, "noDenseERK6d5", quintic; dense = false)
        benchmark_dense(u0, "noDenseAdams", CVODE_Adams(); dense = false)
        benchmark_dense(u0, "noDenseERK6", ARKODE(Sundials.Explicit(); order = 6); dense = false)
        benchmark_dense(u0, "DP5", ARKODE(Sundials.Explicit(); etable = Sundials.DORMAND_PRINCE_7_4_5))
    end
end
